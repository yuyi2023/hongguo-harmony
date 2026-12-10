# 版本管理流程

本仓库是鸿果短剧 HarmonyOS 客户端的唯一源码基线。规则只有一条：**每个可交付版本都必须能从 git 找回。**

## 分支与标签

- 主分支：`main`，始终保持可构建。
- 版本标签：语义化 `v主版本.次版本.修订号`，例如 `v0.6.0`。
- 标签使用附注标签，必须写清本版内容：

```bash
git tag -a v0.6.0 -m "v0.6.0: P0-P6 鸿蒙风格改造
- 系统沉浸光感接入（Tabs 底部 TabBar + ImmersiveMaterial）
- 悬浮玻璃底栏、宽屏侧栏
- 发现/我的/追剧/记录/详情/播放/设置等页面视觉收口
- 低算力降级与深浅色/对比度验收"
```

## 每批改动的固定流程

1. 从 `main` 开始，确认工作区干净：`git status`。
2. 完成一批改动后先构建验证（提交前必须能编译）：

```bash
cd guoapp-harmony
cp build-profile.example.json5 build-profile.json5   # 首次构建：复制模板后在 DevEco 配置签名
/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw assembleHap \
  --mode module -p product=default -p module=entry@default --no-daemon
```

3. 只提交源码、资源与文档；构建产物、`.hvigor`、`oh_modules`、签名文件由 `.gitignore` 排除。
4. 提交并打附注标签，同时更新 `CHANGELOG.md` 对应版本条目：

```bash
git add -A
git commit -m "feat: 本批内容一句话"
git tag -a v0.7.0 -m "v0.7.0: 本批内容明细"
```

5. 如需推送：`git push origin main --tags`。
6. **本地发布归档（每个 GitHub 发布版本必做）**：

```bash
# 归档到 ../releases/hongguo-harmony/v<版本>/
./scripts/archive-release.sh 2.0.13 path/to/release-notes.md
```

归档内容：签名/未签名 HAP、源码快照、`changes.md`、`release-notes.md`、`build-info.txt`、`metadata.json`、`SHA256SUMS.txt`。

> 归档目录含签名 HAP（个人调试证书 + 设备信息），只保存在本机，**不要提交到 git、不要上传到 GitHub 或公开分享**。

## 回滚

- 查看某个版本：`git show v0.6.0`
- 临时回到某版本：`git checkout v0.6.0`
- 以某版本为基线继续开发：`git switch -c fix/from-v0.6.0 v0.6.0`
- 撤销工作区改动：`git restore .`
- 历史基线：`snapshot-p1-final` 与 `_snapshots/guoapp-harmony-p1-final.tar.gz` 永久保留，不要删除。

## 验收材料

`screenshots/` 存放各版本验收拼图与原始截图，随版本一起提交，便于回溯。

## 发布归档位置

每个发布版本的 HAP 与变更文档归档在工作区根目录：

```
releases/hongguo-harmony/v<版本>/
  hongguo-harmony-<版本>-signed.hap     # 本机安装验证用，勿外传
  hongguo-harmony-<版本>-unsigned.hap   # GitHub Release 发布用
  source-v<版本>.tar.gz                 # 对应 tag 的源码快照
  changes.md                            # 本版本变更（取自 CHANGELOG.md）
  release-notes.md                      # Release 说明
  build-info.txt                        # 版本/提交/构建时间
  metadata.json                         # 文件哈希与元数据
  SHA256SUMS.txt
```

`_snapshots/guoapp-harmony-p1-final.tar.gz` 是早期基线，与上述发布归档并列保留。

## 版本记录

- `v0.7.0`：底部栏改版 + 发现短视频流
  - 底栏固定四项：首页 / 发现 / 追剧 / 我的，图标与顺序同步更新。
  - 「发现」改为抖音/红果式全屏短视频流：直接播放首页推荐列表每个作品的第一集，上下滑切换下一条，相邻条目预加载保证切换顺滑。
  - 视频来源与首页推荐一致（`FeedBridge` 共享首页内存列表，避免旧快照错位）。
  - 点标题或「看全集」进入作品播放页；返回保持发现页位置并恢复播放。
  - 历史记录移出底栏，改从「我的 - 全部记录」二级路由进入。
- `v0.6.0`：P0-P6 鸿蒙风格改造（沉浸光感、悬浮玻璃底栏、宽屏侧栏）。
- `snapshot-p1-final`：早期基线快照，永久保留。
