# 鸿果短剧 · HarmonyOS

[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue.svg)](LICENSE)
[![HarmonyOS](https://img.shields.io/badge/platform-HarmonyOS-3d4656.svg)](https://developer.huawei.com/consumer/cn/)
[![ArkTS](https://img.shields.io/badge/language-ArkTS-7CC7FF.svg)](https://developer.huawei.com/consumer/cn/arkts/)

鸿果短剧 HarmonyOS 客户端：使用 ArkTS / ArkUI 原生实现，播放内核为 HarmonyOS AVPlayer，支持发现短视频流、播放页小窗（PiPWindow）、弹幕、追剧、下载与站源模块在线安装。

> 本项目是开源项目 [Xanerix/guoapp](https://github.com/Xanerix/guoapp) 的 **HarmonyOS 移植版**，遵循 GPL-3.0 许可。

## 原项目与移植声明

- 上游项目：**[Xanerix/guoapp](https://github.com/Xanerix/guoapp)**，以 **GNU GPL v3.0** 发布。
- 本项目沿用上游的产品设计、站源模块协议与业务模型，使用 ArkTS / ArkUI 重写了界面与播放层，属于上游项目的衍生作品。
- 上游项目的版权归其原作者所有；本项目新增的鸿蒙端代码同样以 **GPL-3.0** 发布。完整许可见 [LICENSE](LICENSE)。
- 本项目与红果短剧及其他站源运营方**无任何关联**，未获得其授权或认可；相关名称与商标归各自权利人所有。

## 功能

- 首页推荐、榜单、分类浏览与搜索
- 全屏短视频流（上下滑切换，预加载相邻条目）
- 播放页：画质切换、倍速、弹幕、选集、手势切集与进度调节
- 系统小窗（PiPWindow）：切到后台自动进入小窗，支持暂停 / 上一集 / 下一集
- 追剧、观看记录、下载管理（按站源隔离）
- 站源模块：所有站源均从「在线仓库」安装，不随包内置
- 备份与恢复（本地 JSON / WebDAV）、多用户与权限、按站源代理
- 深浅色主题、沉浸光感、宽屏（平板 / 2in1 / TV）适配

## 下载

安装包发布在 [Releases](https://github.com/yuyi2023/hongguo-harmony/releases)。

> **注意**：Release 中的 HAP 为**未签名包**，不能直接安装。请使用 DevEco Studio 的「自动生成签名」或你自己的证书重新签名后再安装。未签名包仅用于源码核验与自行构建。

## 构建

环境要求：

- DevEco Studio 5.x（含 HarmonyOS SDK，工程 `compatibleSdkVersion = 5.0.0(12)`）
- 可用的 HarmonyOS 调试证书（DevEco「File → Project Structure → Signing Configs」自动生成）

```bash
git clone https://github.com/yuyi2023/hongguo-harmony.git
cd hongguo-harmony

# 1. 生成本地构建配置（不含任何签名信息）
cp build-profile.example.json5 build-profile.json5

# 2. 在 DevEco Studio 中打开工程，配置自动签名

# 3. 命令行构建（或直接使用 DevEco 运行）
./scripts/build-hap.sh
```

产物位于 `entry/build/default/outputs/default/`。也可直接执行：

```bash
hvigorw assembleHap --mode module -p product=default -p module=entry@default --no-daemon
```

> `build-profile.json5` 含本机签名信息，已被 `.gitignore` 忽略，请勿提交。工程只提供 `build-profile.example.json5` 模板。

## 站源说明

- 应用**不内置任何站源**。首次安装后请到「我的 → 站源模块 → 在线仓库」自行安装。
- 在线仓库索引来自 [guoapp-modules/index](https://github.com/guoapp-modules/index)，模块由第三方维护。
- 站源模块会访问其声明的第三方站点；从文件或地址安装的模块未经审核，请只安装可信来源的模块，由此产生的后果由使用者自行承担。

## 隐私

- 应用不收集、不上传任何个人信息，不含统计 / 埋点 / 广告 SDK。
- 观看记录、追剧、搜索、账号头像等数据仅保存在本机应用沙箱。
- 应用本身不记录、不上报 IP 或网络环境信息；访问站源时由设备直接连接第三方服务器（该通信过程对第三方服务器可见的来源 IP 属互联网通信固有行为）。
- 详细说明见 [PRIVACY.md](PRIVACY.md)。

## 免责声明（摘要）

- 本项目仅供个人学习与技术研究，**不收费、不提供任何付费服务**。
- 应用**不存储、不上传、不分发任何影视内容**；内容均来自用户自行安装的第三方站源，版权归原权利人所有；应用不解除源站 VIP 或其他授权限制。
- 通过本应用观看或下载的内容仅供试看与学习交流，**请于 24 小时内删除**；喜欢请支持正版。
- **不得在任何公开平台宣传、分享本应用安装包、下载链接或通过本应用获取的内容**。
- 使用者应遵守所在地法律法规及站点服务条款，**不得用于违法或商业用途**；因使用本项目产生的一切后果由使用者自行承担。
- 本项目按「现状」提供，不对可用性、稳定性或适用性作任何保证。
- 如认为本项目侵犯你的合法权益，请通过 [Issue](https://github.com/yuyi2023/hongguo-harmony/issues) 联系，核实后及时处理。

完整条款见 [DISCLAIMER.md](DISCLAIMER.md)。

## 目录结构

```
guoapp-harmony/
├─ AppScope/                 应用级配置与资源
├─ entry/
│  └─ src/main/
│     ├─ ets/
│     │  ├─ entryability/    应用入口 Ability
│     │  ├─ pages/           首页 / 发现 / 播放 / 设置等页面
│     │  ├─ player/          AVPlayer 与 PiP 小窗管理
│     │  ├─ source/          站源管理、模块运行时、在线仓库
│     │  ├─ download/        下载管理
│     │  ├─ model/           数据模型与主题
│     │  ├─ store/           本地存储与导航
│     │  └─ components/      通用组件
│     └─ resources/          资源与 rawfile（不含站源模块）
├─ scripts/build-hap.sh      本地构建脚本
├─ build-profile.example.json5
└─ VERSIONING.md             版本流程
```

## 版本

当前版本 `2.0.13`，变更记录见 [CHANGELOG.md](CHANGELOG.md)。版本号与标签规范见 [VERSIONING.md](VERSIONING.md)。

## 致谢

- 上游项目：[Xanerix/guoapp](https://github.com/Xanerix/guoapp)
- 站源模块索引：[guoapp-modules](https://github.com/guoapp-modules)

## 许可

本项目以 [GNU GPL v3.0](LICENSE) 发布。第三方依赖与站源模块遵循各自许可证。
