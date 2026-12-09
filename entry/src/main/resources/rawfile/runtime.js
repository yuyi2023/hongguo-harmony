/*
 * 站源 JS 运行时（对齐原版 guoapp native/core/module_script.go + module_host.go）
 * 模块在 WebView 中同步执行，host.fetch 等通过同步 JavaScriptProxy 回调 ArkTS。
 */
(function () {
  'use strict';

  var modules = Object.create(null);
  var caches = Object.create(null);
  var invokeDeadline = 0;
  var loadedAt = Date.now();

  function bytesOf(value) {
    if (value === null || value === undefined) {
      return new Uint8Array(0);
    }
    if (typeof value === 'string') {
      return new TextEncoder().encode(value);
    }
    if (value instanceof Uint8Array) {
      return value;
    }
    if (value instanceof ArrayBuffer) {
      return new Uint8Array(value);
    }
    if (ArrayBuffer.isView(value)) {
      return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    }
    if (Array.isArray(value)) {
      return new Uint8Array(value);
    }
    throw new TypeError('需要字符串或字节数组');
  }

  function base64Of(bytes) {
    var text = '';
    for (var index = 0; index < bytes.length; index += 0x8000) {
      text += String.fromCharCode.apply(null, bytes.subarray(index, index + 0x8000));
    }
    return btoa(text);
  }

  function bytesOfBase64(text) {
    var binary = atob(text);
    var bytes = new Uint8Array(binary.length);
    for (var index = 0; index < binary.length; index++) {
      bytes[index] = binary.charCodeAt(index);
    }
    return bytes;
  }

  function hexOf(bytes) {
    var text = '';
    for (var index = 0; index < bytes.length; index++) {
      text += (bytes[index] < 16 ? '0' : '') + bytes[index].toString(16);
    }
    return text;
  }

  function bytesOfHex(text) {
    var value = String(text).trim();
    if (value.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(value)) {
      throw new Error('十六进制内容无效');
    }
    var bytes = new Uint8Array(value.length / 2);
    for (var index = 0; index < bytes.length; index++) {
      bytes[index] = parseInt(value.substr(index * 2, 2), 16);
    }
    return bytes;
  }

  function wordArrayOf(bytes) {
    var words = [];
    for (var index = 0; index < bytes.length; index++) {
      words[index >>> 2] |= bytes[index] << (24 - (index % 4) * 8);
    }
    return CryptoJS.lib.WordArray.create(words, bytes.length);
  }

  function bytesOfWordArray(wordArray) {
    var bytes = new Uint8Array(wordArray.sigBytes);
    for (var index = 0; index < wordArray.sigBytes; index++) {
      bytes[index] = (wordArray.words[index >>> 2] >>> (24 - (index % 4) * 8)) & 0xff;
    }
    return bytes;
  }

  function aesCbc(key, iv, data, encrypt) {
    key = bytesOf(key);
    iv = bytesOf(iv);
    data = bytesOf(data);
    if (![16, 24, 32].includes(key.length)) {
      throw new Error('AES 密钥长度无效');
    }
    if (iv.length !== 16 || data.length % 16 !== 0) {
      throw new Error('AES 向量或数据长度无效');
    }
    var options = { iv: wordArrayOf(iv), mode: CryptoJS.mode.CBC, padding: CryptoJS.pad.NoPadding };
    var result = encrypt
      ? CryptoJS.AES.encrypt(wordArrayOf(data), wordArrayOf(key), options)
      : CryptoJS.AES.decrypt({ ciphertext: wordArrayOf(data) }, wordArrayOf(key), options);
    return bytesOfWordArray(result.ciphertext || result);
  }

  function nativeCall(method, args) {
    if (typeof GuoHost === 'undefined' || GuoHost === null) {
      throw new Error('原生桥未就绪');
    }
    var startedAt = Date.now();
    var packed = GuoHost.call(JSON.stringify({ m: method, a: args === undefined ? null : args }));
    if (method !== 'log' && method !== 'poll') {
      try {
        GuoHost.call(JSON.stringify({
          m: 'log',
          a: 'host ' + method + ' ' + (Date.now() - startedAt) + 'ms size=' + packed.length
        }));
      } catch (ignored) {
      }
    }
    var parsed = JSON.parse(packed);
    if (!parsed || !parsed.ok) {
      var error = new Error((parsed && parsed.error) || '原生调用失败');
      if (parsed) {
        if (parsed.status !== undefined) error.status = parsed.status;
        if (parsed.blocked !== undefined) error.blocked = parsed.blocked;
        if (parsed.oversized !== undefined) error.oversized = parsed.oversized;
        if (parsed.backoff !== undefined) error.backoff = parsed.backoff;
        if (parsed.body !== undefined) error.body = parsed.body;
      }
      throw error;
    }
    return parsed.value;
  }

  function scriptTarget() {
    if (typeof globalThis !== 'undefined') {
      return globalThis;
    }
    if (typeof self !== 'undefined') {
      return self;
    }
    return window;
  }

  // 站源逻辑是同步的，但原生网络请求必须异步执行。这里在 WebView 线程内轮询原生结果，
  // 既不阻塞应用 UI 线程，也避免 requestSync 在 libhttp 中触发崩溃。
  function busyWait(milliseconds) {
    var until = Date.now() + milliseconds;
    while (Date.now() < until) {
      // 阻塞 WebView 线程，等待原生网络回调。
    }
  }

  function waitFetch(request, initial) {
    var response = initial;
    if (!response || !response.pending) {
      return response;
    }
    var timeout = Math.min(Math.max(Number(request.timeoutMs) || 12000, 1000), 20000);
    var deadline = Date.now() + timeout + 5000;
    while (Date.now() < deadline) {
      var polled = nativeCall('poll', { id: response.pending });
      if (!polled || !polled.pending) {
        return polled;
      }
      busyWait(16);
    }
    throw new Error('网络请求超时');
  }

  function fetchRaw(request) {
    if (invokeDeadline > 0 && Date.now() > invokeDeadline) {
      throw new Error('站源请求超时，请切换其它站源重试');
    }
    var nativeRequest = {
      method: request.method || 'GET',
      url: request.url,
      headers: request.headers || {},
      body: request.body === null || request.body === undefined ? null : base64Of(bytesOf(request.body)),
      binary: request.binary === true,
      timeoutMs: request.timeoutMs || 0,
      limit: request.limit || 0,
      followRedirects: request.followRedirects !== false,
      anyStatus: request.anyStatus === true,
      acceptStatus: request.acceptStatus || []
    };
    var response = waitFetch(nativeRequest, nativeCall('fetch', nativeRequest));
    var body = response.binary ? bytesOfBase64(response.body || '') : (response.body || '');
    var result = {
      status: response.status,
      headers: response.headers || {},
      body: body,
      url: response.url || request.url,
      blocked: response.blocked === true,
      oversized: response.oversized === true
    };
    var accepted = (request.acceptStatus || []).indexOf(result.status) >= 0;
    if (!request.anyStatus && !accepted && (result.status < 200 || result.status >= 300 || result.blocked)) {
      var error = new Error(result.status === 0 ? '网络不可达（连接被拒绝或超时）' : 'HTTP ' + result.status);
      error.status = result.status;
      error.body = result.body;
      error.blocked = result.blocked;
      error.oversized = result.oversized;
      throw error;
    }
    return result;
  }

  function fetchText(request) {
    var urls = [request.url].concat(Array.isArray(request.mirrors) ? request.mirrors : []);
    var headers = {};
    if (request.referer) {
      headers.Referer = request.referer;
    }
    if (request.userAgent) {
      headers['User-Agent'] = request.userAgent;
    }
    if (request.cookie) {
      headers.Cookie = request.cookie;
    }
    if (request.noCache) {
      headers['Cache-Control'] = 'no-cache';
    }
    var started = Date.now();
    var lastError = null;
    for (var index = 0; index < urls.length; index++) {
      var address = urls[index];
      if (!address) {
        continue;
      }
      var elapsed = Date.now() - started;
      if (elapsed > 20000) {
        break;
      }
      try {
        var response = fetchRaw({
          method: request.body ? 'POST' : 'GET',
          url: address,
          headers: headers,
          body: request.body || null,
          timeoutMs: Math.min(7000, Math.max(2000, 20000 - elapsed)),
          followRedirects: true
        });
        return { body: response.body, url: response.url };
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError || new Error('网页请求失败');
  }

  function parseHtml(text) {
    if (typeof text !== 'string') {
      text = String(text);
    }
    var document = new DOMParser().parseFromString(text, 'text/html');
    return convertNode(document);
  }

  function convertNode(node) {
    if (node.nodeType === 3) {
      return { text: node.nodeValue };
    }
    if (node.nodeType === 9) {
      var rootChildren = [];
      for (var rootChild = node.firstChild; rootChild !== null; rootChild = rootChild.nextSibling) {
        var rootValue = convertNode(rootChild);
        if (rootValue !== null) {
          rootChildren.push(rootValue);
        }
      }
      return { children: rootChildren };
    }
    if (node.nodeType !== 1) {
      return null;
    }
    var converted = { tag: node.tagName.toLowerCase() };
    var attrs = null;
    for (var index = 0; index < node.attributes.length; index++) {
      var attribute = node.attributes[index];
      attrs = attrs || {};
      attrs[attribute.name] = attribute.value;
    }
    if (attrs !== null) {
      converted.attrs = attrs;
    }
    var children = [];
    for (var child = node.firstChild; child !== null; child = child.nextSibling) {
      var value = convertNode(child);
      if (value !== null) {
        children.push(value);
      }
    }
    if (children.length > 0) {
      converted.children = children;
    }
    return converted;
  }

  function parseUrl(raw) {
    var address;
    try {
      address = new URL(String(raw));
    } catch (error) {
      throw new Error('地址无效');
    }
    return {
      scheme: address.protocol.replace(/:$/, ''),
      host: address.host,
      hostname: address.hostname,
      port: address.port,
      path: address.pathname,
      query: address.search.replace(/^\?/, ''),
      fragment: address.hash.replace(/^#/, ''),
      userInfo: address.username !== '' || address.password !== '',
      href: address.href
    };
  }

  function resolveUrl(base, reference) {
    try {
      return new URL(String(reference), String(base)).href;
    } catch (error) {
      throw new Error('地址无效');
    }
  }

  function preserveIntegers(text) {
    var source = String(text);
    var output = '';
    var inString = false;
    var escaped = false;
    for (var index = 0; index < source.length;) {
      var char = source[index];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char === '\\') {
          escaped = true;
        } else if (char === '"') {
          inString = false;
        }
        output += char;
        index++;
        continue;
      }
      if (char === '"') {
        inString = true;
        output += char;
        index++;
        continue;
      }
      if (char === '-' || (char >= '0' && char <= '9')) {
        var end = index + 1;
        while (end < source.length && '0123456789+-.eE'.indexOf(source[end]) >= 0) {
          end++;
        }
        var token = source.slice(index, end);
        if (!/[.eE+]/.test(token)) {
          var number = Number(token);
          if (!isFinite(number) || Math.abs(number) > 9007199254740991) {
            output += '"' + token + '"';
            index = end;
            continue;
          }
        }
        output += token;
        index = end;
        continue;
      }
      output += char;
      index++;
    }
    return output;
  }

  function cacheGet(cache, key) {
    var entry = cache[key];
    if (!entry) {
      return null;
    }
    if (entry.expires > 0 && entry.expires <= Date.now()) {
      delete cache[key];
      return null;
    }
    return entry.value;
  }

  function cacheSet(cache, key, value, ttl) {
    if (value === null || value === undefined) {
      delete cache[key];
      return null;
    }
    var text = String(value);
    if (text.length > 1048576) {
      throw new Error('缓存内容过大');
    }
    cache[key] = { value: text, expires: ttl > 0 ? Date.now() + ttl : 0 };
    return null;
  }

  function makeHost(id) {
    var moduleCache = caches[id] || (caches[id] = Object.create(null));
    var exclusiveDepth = 0;
    var host = {
      source: id,
      dramaId: function (sourceId) {
        return id + ':' + String(sourceId || '').trim();
      },
      chapterId: function (sourceId, key) {
        return id + ':' + String(sourceId || '').trim() + ':' + String(key || '').trim();
      },
      fetch: fetchRaw,
      fetchText: fetchText,
      fetchPlaylist: function (request) {
        var response = fetchText({
          url: request.url,
          referer: request.referer,
          cookie: request.credentials && request.credentials.cookie,
          userAgent: request.credentials && request.credentials.userAgent
        });
        return { playlist: response.body, url: response.url, durationMs: 0 };
      },
      resolveRedirects: function (urls) {
        var list = Array.isArray(urls) ? urls : [];
        if (list.length > 32) {
          throw new Error('重定向解析数量超过上限 32');
        }
        var resolved = [];
        for (var index = 0; index < list.length; index++) {
          var raw = String(list[index] === null || list[index] === undefined ? '' : list[index]).trim();
          resolved.push(raw);
          if (!raw) {
            continue;
          }
          try {
            var response = fetchRaw({
              method: 'GET',
              url: raw,
              headers: {},
              body: null,
              timeoutMs: 8000,
              limit: 4096,
              followRedirects: true,
              anyStatus: true
            });
            if (response && typeof response.url === 'string' && response.url.length > 0) {
              resolved[index] = response.url;
            }
          } catch (ignored) {
          }
        }
        return resolved;
      },
      prepareWebMedia: function (media) {
        return nativeCall('prepareMedia', media || {});
      },
      finishMedia: function (media) {
        return nativeCall('prepareMedia', media || {});
      },
      parseHtml: parseHtml,
      parseUrl: parseUrl,
      resolveUrl: resolveUrl,
      preferredSite: function () {
        return '';
      },
      retries: function () {
        return 3;
      },
      maxPages: function () {
        return 60;
      },
      reserve: function () {
        return 0;
      },
      sleep: function (milliseconds) {
        var limit = Math.min(Math.max(Number(milliseconds) || 0, 0), 10000);
        var until = Date.now() + limit;
        while (Date.now() < until) {
          // 站源模块同步执行，这里按原版语义阻塞等待。
        }
        return null;
      },
      randomBytes: function (size) {
        if (size < 0 || size > 1024) {
          throw new Error('随机字节数无效');
        }
        var bytes = new Uint8Array(size);
        crypto.getRandomValues(bytes);
        return bytes;
      },
      utf8Encode: function (text) {
        return new TextEncoder().encode(text);
      },
      utf8Decode: function (data) {
        return new TextDecoder('utf-8').decode(bytesOf(data));
      },
      hexEncode: function (data) {
        return hexOf(bytesOf(data));
      },
      hexDecode: bytesOfHex,
      base64Encode: function (data) {
        return base64Of(bytesOf(data));
      },
      base64Decode: function (text) {
        var value = String(text).trim().replace(/\s+/g, '');
        if (value.length % 4 !== 0) {
          value += '='.repeat(4 - (value.length % 4));
        }
        try {
          return bytesOfBase64(value);
        } catch (error) {
          throw new Error('Base64 内容无效');
        }
      },
      md5: function (data) {
        return bytesOfWordArray(CryptoJS.MD5(wordArrayOf(bytesOf(data))));
      },
      sha256: function (data) {
        return bytesOfWordArray(CryptoJS.SHA256(wordArrayOf(bytesOf(data))));
      },
      sha512: function (data) {
        return bytesOfWordArray(CryptoJS.SHA512(wordArrayOf(bytesOf(data))));
      },
      isKnown: function () {
        return false;
      },
      reportProgress: function () {
        return null;
      },
      catalogContext: function () {
        return { more: false, background: false };
      },
      aesCbcEncrypt: function (key, iv, data) {
        return aesCbc(key, iv, data, true);
      },
      aesCbcDecrypt: function (key, iv, data) {
        return aesCbc(key, iv, data, false);
      },
      gzip: function (data) {
        return pako.gzip(bytesOf(data));
      },
      gunzip: function (data) {
        try {
          return pako.ungzip(bytesOf(data));
        } catch (error) {
          throw new Error('gzip 内容无效');
        }
      },
      cacheGet: function (key) {
        return cacheGet(moduleCache, key);
      },
      cacheSet: function (key, value, ttl) {
        return cacheSet(moduleCache, key, value, ttl);
      },
      loadState: function (name) {
        return nativeCall('loadState', { name: id + '/' + String(name) });
      },
      saveState: function (name, value) {
        nativeCall('saveState', { name: id + '/' + String(name), value: String(value) });
        return null;
      },
      preserveIntegers: preserveIntegers,
      exclusive: function (call) {
        if (typeof call !== 'function') {
          throw new TypeError('exclusive 需要一个函数');
        }
        if (exclusiveDepth > 0) {
          throw new TypeError('exclusive 不可重入');
        }
        exclusiveDepth++;
        try {
          return call();
        } finally {
          exclusiveDepth--;
        }
      },
      log: function (message) {
        console.log('[module:' + id + '] ' + String(message));
      },
      toLowerCase: function (value) {
        return String(value).toLowerCase();
      }
    };
    return host;
  }

  function load(id, sourceBase64, manifestJson) {
    var source = new TextDecoder('utf-8').decode(bytesOfBase64(sourceBase64));
    var manifest = {};
    try {
      manifest = JSON.parse(manifestJson || '{}');
    } catch (error) {
      manifest = {};
    }
    var module = { exports: {} };
    var factory = new Function('module', 'exports', 'host', 'console', source + '\n//# sourceURL=' + id + '.js');
    factory(module, module.exports, makeHost(id), console);
    modules[id] = { exports: module.exports, manifest: manifest };
    return { ok: true };
  }

  function invoke(id, name, encodedArguments) {
    try {
      var module = modules[id];
      if (!module) {
        throw new Error('站源模块未加载：' + id);
      }
      var target = module.exports[name];
      if (typeof target !== 'function') {
        throw new Error('模块未导出函数 ' + name);
      }
      invokeDeadline = Date.now() + 25000;
      var decoded = JSON.parse(encodedArguments || '[]');
      var callArguments = Array.isArray(decoded) ? decoded : [decoded];
      var result = target.apply(module.exports, callArguments);
      if (result instanceof Promise) {
        throw new Error('模块函数 ' + name + ' 不能是异步函数');
      }
      var encodedResult = JSON.stringify({ ok: true, result: result === undefined ? null : result });
      try {
        GuoHost.call(JSON.stringify({ m: 'log', a: 'invoke done ' + name + ' size=' + encodedResult.length }));
      } catch (ignored) {
      }
      return encodedResult;
    } catch (error) {
      return JSON.stringify({
        ok: false,
        error: (error && error.message) ? error.message : String(error),
        stack: (error && error.stack) ? String(error.stack).substring(0, 900) : '',
        status: error && error.status,
        blocked: error && error.blocked,
        oversized: error && error.oversized,
        backoff: error && error.backoff
      });
    }
  }

  function invalidate(id) {
    delete modules[id];
    delete caches[id];
    return { ok: true };
  }

  function selfTest() {
    var result = {
      ok: true,
      userAgent: navigator.userAgent,
      newFunction: typeof new Function,
      cryptoJs: typeof CryptoJS,
      pako: typeof pako,
      proxy: typeof GuoHost,
      uptime: Date.now() - loadedAt
    };
    try {
      result.ping = nativeCall('ping', null);
    } catch (error) {
      result.ping = 'ERR ' + error.message;
    }
    try {
      var probeRequest = {
        method: 'GET',
        url: 'https://www.baidu.com/',
        headers: {},
        body: null,
        binary: false,
        timeoutMs: 8000,
        limit: 0,
        followRedirects: true
      };
      var probe = waitFetch(probeRequest, nativeCall('fetch', probeRequest));
      result.fetch = probe.status + ':' + String(probe.body || '').length;
    } catch (error) {
      result.fetch = 'ERR ' + error.message;
    }
    return JSON.stringify(result);
  }

  scriptTarget().GuoRuntime = {
    load: load,
    invoke: invoke,
    invalidate: invalidate,
    selfTest: selfTest
  };
})();
