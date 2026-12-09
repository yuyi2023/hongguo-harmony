import { connection, socket } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppContext, AppStore } from '../store/AppStore';
import { SourceManager } from './SourceManager';

const TAG: string = 'guoapp-lan';
const PORT: number = 8899;
const MAX_UPLOAD: number = 64 * 1024 * 1024;

class UploadState {
  chunks: Uint8Array[] = [];
  total: number = 0;
  headerLength: number = -1;
  contentLength: number = 0;
  name: string = '';
  method: string = '';
  path: string = '';
  done: boolean = false;
}

/**
 * 局域网安装：手机开一个 HTTP 服务，电脑浏览器把模块 zip 直接 POST 上来，
 * 保存到缓存后按手动层安装。仅在同一 Wi-Fi 下可用。
 */
export class LanTransfer {
  static readonly instance: LanTransfer = new LanTransfer();

  private server: socket.TCPSocketServer | undefined = undefined;
  private running: boolean = false;
  private ip: string = '';

  isRunning(): boolean {
    return this.running;
  }

  localAddress(): string {
    if (this.ip.length === 0) {
      this.ip = this.detectIp();
    }
    return this.ip;
  }

  displayUrl(): string {
    if (!this.running) {
      return '';
    }
    return 'http://' + this.localAddress() + ':' + PORT;
  }

  private detectIp(): string {
    try {
      const net: connection.NetHandle = connection.getDefaultNetSync();
      if (net === undefined || net === null || net.netId === 0) {
        return '';
      }
      const props: connection.ConnectionProperties = connection.getConnectionPropertiesSync(net);
      for (const link of props.linkAddresses) {
        if (link.address.family === 1) {
          const value: string = link.address.address;
          if (value.length > 0 && value.indexOf('127.') !== 0) {
            return value;
          }
        }
      }
    } catch (error) {
      hilog.warn(0x0001, TAG, 'detect ip failed: %{public}s', (error as Error).message);
    }
    return '';
  }

  async start(): Promise<string> {
    if (this.running) {
      return this.displayUrl();
    }
    this.ip = this.detectIp();
    const server: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    this.server = server;
    server.on('connect', (client: socket.TCPSocketConnection) => {
      this.handleConnection(client);
    });
    const address: socket.NetAddress = { address: '0.0.0.0', port: PORT, family: 1 };
    await server.listen(address);
    this.running = true;
    hilog.info(0x0001, TAG, 'lan server listening on %{public}s:%{public}d', this.ip, PORT);
    return this.displayUrl();
  }

  async stop(): Promise<void> {
    if (!this.running) {
      return;
    }
    this.running = false;
    const server: socket.TCPSocketServer | undefined = this.server;
    this.server = undefined;
    if (server !== undefined) {
      try {
        await server.close();
      } catch (error) {
        hilog.warn(0x0001, TAG, 'close lan server failed: %{public}s', (error as Error).message);
      }
    }
  }

  private handleConnection(client: socket.TCPSocketConnection): void {
    const state: UploadState = new UploadState();
    client.on('message', (info: socket.SocketMessageInfo) => {
      this.consume(client, state, new Uint8Array(info.message));
    });
    client.on('error', () => {
      this.closeQuietly(client);
    });
  }

  private consume(client: socket.TCPSocketConnection, state: UploadState,
    chunk: Uint8Array): void {
    if (state.done) {
      return;
    }
    if (chunk.length > 0) {
      state.chunks.push(chunk);
      state.total += chunk.length;
    }
    if (state.headerLength < 0) {
      const head: string = this.peekString(state);
      const mark: number = head.indexOf('\r\n\r\n');
      if (mark < 0) {
        if (state.total > 65536) {
          state.done = true;
          this.respond(client, 400, '请求头过大');
        }
        return;
      }
      state.headerLength = mark + 4;
      this.parseHead(state, head.substring(0, mark));
      if (state.method === 'GET' && state.path.indexOf('/backup.json') === 0) {
        state.done = true;
        this.respond(client, 200, AppStore.instance.exportBackup());
        return;
      }
      if (state.method === 'GET' && state.path.indexOf('/webdav') === 0) {
        state.done = true;
        this.respond(client, 200, this.webdavPage());
        return;
      }
      if (state.method === 'GET') {
        state.done = true;
        this.respond(client, 200, this.page());
        return;
      }
      if (state.method !== 'POST') {
        state.done = true;
        this.respond(client, 405, '仅支持 GET / POST');
        return;
      }
      if (state.contentLength <= 0) {
        state.done = true;
        this.respond(client, 400, '上传内容为空');
        return;
      }
      if (state.contentLength > MAX_UPLOAD) {
        state.done = true;
        this.respond(client, 413, '文件超过 64MB');
        return;
      }
    }
    if (state.total < state.headerLength + state.contentLength) {
      return;
    }
    state.done = true;
    const all: Uint8Array = this.concat(state.chunks);
    const body: Uint8Array = all.slice(state.headerLength, state.headerLength + state.contentLength);
    if (state.path.indexOf('/backup.json') === 0) {
      try {
        const raw: string = util.TextDecoder.create('utf-8').decodeToString(body);
        this.respond(client, 200, AppStore.instance.importBackup(raw));
      } catch (error) {
        this.respond(client, 400, '备份格式不正确');
      }
      return;
    }
    if (state.path.indexOf('/webdav') === 0) {
      try {
        const form: string = util.TextDecoder.create('utf-8').decodeToString(body);
        this.saveWebdav(form);
        this.respond(client, 200, 'WebDAV 配置已保存，请回到手机端继续。');
      } catch (error) {
        this.respond(client, 400, '保存失败');
      }
      return;
    }
    this.saveAndInstall(client, state, body);
  }

  private peekString(state: UploadState): string {
    const all: Uint8Array = this.concat(state.chunks);
    const size: number = Math.min(all.length, 16384);
    try {
      return util.TextDecoder.create('utf-8').decodeToString(all.slice(0, size));
    } catch (error) {
      return '';
    }
  }

  private parseHead(state: UploadState, head: string): void {
    const lines: string[] = head.split('\r\n');
    if (lines.length === 0) {
      return;
    }
    const first: string[] = lines[0].split(' ');
    state.method = first.length > 0 ? first[0].toUpperCase() : '';
    state.path = first.length > 1 ? first[1] : '';
    for (let index = 1; index < lines.length; index++) {
      const line: string = lines[index];
      const colon: number = line.indexOf(':');
      if (colon <= 0) {
        continue;
      }
      const key: string = line.substring(0, colon).trim().toLowerCase();
      const value: string = line.substring(colon + 1).trim();
      if (key === 'content-length') {
        const parsed: number = Number(value);
        state.contentLength = Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
      }
    }
    const query: number = state.path.indexOf('?');
    if (query >= 0) {
      const params: string[] = state.path.substring(query + 1).split('&');
      for (const param of params) {
        const eq: number = param.indexOf('=');
        const key: string = eq >= 0 ? param.substring(0, eq) : param;
        if (key === 'name' && eq >= 0) {
          try {
            state.name = decodeURIComponent(param.substring(eq + 1));
          } catch (error) {
            state.name = param.substring(eq + 1);
          }
        }
      }
    }
  }

  private saveAndInstall(client: socket.TCPSocketConnection, state: UploadState,
    body: Uint8Array): void {
    const context = AppContext.context;
    if (context === undefined) {
      this.respond(client, 500, '应用上下文未就绪');
      return;
    }
    const safeName: string = state.name.length > 0 ? state.name : 'module.zip';
    const path: string = context.cacheDir + '/lan_' + Date.now() + '_' +
      safeName.replace(/[^a-zA-Z0-9._-]/g, '_');
    try {
      const file: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(file.fd, body.buffer);
      } finally {
        fileIo.closeSync(file);
      }
    } catch (error) {
      this.respond(client, 500, '保存上传文件失败');
      return;
    }
    SourceManager.instance.installCustomFile(path, true)
      .then((meta) => {
        this.respond(client, 200, '安装成功：' + meta.name + ' v' + meta.version + '\n可以关闭此页面。');
      })
      .catch((error: Error) => {
        this.respond(client, 500, '安装失败：' + error.message);
      });
  }

  private respond(client: socket.TCPSocketConnection, code: number, body: string): void {
    const bytes: Uint8Array = new util.TextEncoder().encodeInto(body);
    const reason: string = code === 200 ? 'OK' : (code === 400 ? 'Bad Request' :
      (code === 405 ? 'Method Not Allowed' : (code === 413 ? 'Payload Too Large' : 'Error')));
    const header: string = 'HTTP/1.1 ' + code + ' ' + reason + '\r\n' +
      'Content-Type: text/plain; charset=utf-8\r\n' +
      'Content-Length: ' + bytes.length + '\r\n' +
      'Connection: close\r\n\r\n';
    const head: Uint8Array = new util.TextEncoder().encodeInto(header);
    const packet: Uint8Array = new Uint8Array(head.length + bytes.length);
    packet.set(head, 0);
    packet.set(bytes, head.length);
    client.send({ data: packet.buffer }).then(() => {
      this.closeQuietly(client);
    }).catch((error: Error) => {
      hilog.warn(0x0001, TAG, 'respond failed: %{public}s', error.message);
      this.closeQuietly(client);
    });
  }

  private closeQuietly(client: socket.TCPSocketConnection): void {
    try {
      client.close();
    } catch (error) {
    }
  }

  private concat(chunks: Uint8Array[]): Uint8Array {
    if (chunks.length === 1) {
      return chunks[0];
    }
    let total: number = 0;
    for (const chunk of chunks) {
      total += chunk.length;
    }
    const result: Uint8Array = new Uint8Array(total);
    let offset: number = 0;
    for (const chunk of chunks) {
      result.set(chunk, offset);
      offset += chunk.length;
    }
    return result;
  }

  private decode(value: string): string {
    try {
      return decodeURIComponent(value.replace(/\+/g, ' '));
    } catch (error) {
      return value;
    }
  }

  private saveWebdav(form: string): void {
    const fields: Map<string, string> = new Map<string, string>();
    for (const pair of form.split('&')) {
      const index: number = pair.indexOf('=');
      if (index > 0) {
        fields.set(pair.substring(0, index), this.decode(pair.substring(index + 1)));
      }
    }
    AppStore.instance.updateSettings((settings) => {
      settings.webdavUrl = (fields.get('url') ?? '').trim();
      settings.webdavUser = (fields.get('user') ?? '').trim();
      settings.webdavPassword = fields.get('password') ?? '';
    });
  }

  private webdavPage(): string {
    return '<!doctype html><html lang="zh"><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<title>鸿果短剧 · WebDAV 配置</title><style>' +
      'body{font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;' +
      'background:#121316;color:#eee;margin:0;padding:28px;line-height:1.6}' +
      '.card{max-width:520px;margin:0 auto;background:#1d1f24;border-radius:16px;padding:24px}' +
      'h1{font-size:20px;margin:0 0 8px}p{color:#9aa0aa;font-size:13px}' +
      'label{display:block;font-size:12px;color:#9aa0aa;margin:14px 0 4px}' +
      'input{width:100%;padding:12px;border:1px solid #3a3f47;border-radius:10px;' +
      'background:#15171b;color:#ddd;box-sizing:border-box}' +
      'button{width:100%;padding:13px;margin-top:20px;border:0;border-radius:999px;' +
      'background:#ff6b4a;color:#fff;font-size:15px;font-weight:600}' +
      'pre{white-space:pre-wrap;font-size:13px;color:#8fd6a6;margin-top:16px}</style>' +
      '</head><body><div class="card"><h1>WebDAV 配置</h1>' +
      '<p>填写后点击保存，配置会写入同一局域网内的手机，密码仅保存在本机。</p>' +
      '<label>服务器地址</label><input id="url" placeholder="https://dav.example.com/guoapp">' +
      '<label>用户名</label><input id="user" placeholder="用户名">' +
      '<label>密码 / 应用密码</label><input id="password" type="password" placeholder="密码">' +
      '<button onclick="save()">保存到手机</button><pre id="s"></pre></div><script>' +
      'async function save(){var u=document.getElementById("url").value.trim();' +
      'if(!u){document.getElementById("s").textContent="请填写服务器地址";return}' +
      'document.getElementById("s").textContent="保存中…";' +
      'try{var body="url="+encodeURIComponent(u)+"&user="+' +
      'encodeURIComponent(document.getElementById("user").value)+"&password="+' +
      'encodeURIComponent(document.getElementById("password").value);' +
      'var r=await fetch("/webdav",{method:"POST",headers:{"Content-Type":' +
      '"application/x-www-form-urlencoded"},body:body});' +
      'document.getElementById("s").textContent=await r.text()}catch(e){' +
      'document.getElementById("s").textContent="保存失败："+e}}' +
      '</script></body></html>';
  }

  private page(): string {
    return '<!doctype html><html lang="zh"><head><meta charset="utf-8">' +
      '<meta name="viewport" content="width=device-width,initial-scale=1">' +
      '<title>鸿果短剧 · 局域网安装</title><style>' +
      'body{font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;' +
      'background:#121316;color:#eee;margin:0;padding:28px;line-height:1.6}' +
      '.card{max-width:520px;margin:0 auto;background:#1d1f24;border-radius:16px;padding:24px}' +
      'h1{font-size:20px;margin:0 0 8px}p{color:#9aa0aa;font-size:13px}' +
      'input[type=file]{width:100%;padding:14px;border:1px dashed #3a3f47;border-radius:12px;' +
      'background:#15171b;color:#ddd;box-sizing:border-box;margin:14px 0}' +
      'button{width:100%;padding:13px;border:0;border-radius:999px;background:#ff6b4a;' +
      'color:#fff;font-size:15px;font-weight:600}pre{white-space:pre-wrap;font-size:13px;' +
      'color:#8fd6a6;margin-top:16px}</style></head><body><div class="card">' +
      '<h1>鸿果短剧 · 局域网安装</h1>' +
      '<p>选择站源模块 zip（内含 manifest.json 与 main.js），上传后会在手机端自动安装到「手动」层。</p>' +
      '<input id="f" type="file" accept=".zip,application/zip">' +
      '<button onclick="up()">上传并安装</button><pre id="s"></pre></div><script>' +
      'async function up(){var f=document.getElementById("f").files[0];' +
      'if(!f){document.getElementById("s").textContent="请先选择 zip 文件";return}' +
      'document.getElementById("s").textContent="上传中…";' +
      'try{var r=await fetch("/upload?name="+encodeURIComponent(f.name),{method:"POST",body:f});' +
      'document.getElementById("s").textContent=await r.text()}catch(e){' +
      'document.getElementById("s").textContent="上传失败："+e}}' +
      '</script></body></html>';
  }
}
