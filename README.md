# Muse iOS 16 壳

官方 Muse App 要求 iOS 18.0 以上。这个工程是一个自己编译的 WKWebView 壳，
加载 muse.ai，最低支持 **iOS 16.0**，编译成未签名 IPA 后用
TrollStore（巨魔）安装，永久有效，不用 7 天续签。

登录的是你自己的 Muse 账号，聊天、Feed、Ideas、Goals、Library
都是网页版的完整功能。登录 Cookie 持久保存，杀掉 App 不会掉登录。

原生界面（v1.6）：
- 对话页：原生聊天界面（气泡、流式回复、本地记录、快捷提问），
  左上角对话列表含主聊天和旁聊，可展开/收缩、新建旁聊，
  本地记录按对话分开保存；Muse 名字和头像自动从网页同步
  Muse 没有公开的聊天 API，发送和读回复通过脚本驱动 muse.ai
  页面完成，这是所有非官方客户端的原理；审批、文件、作品等
  复杂交互在网页页处理
- 首页仪表盘：登录状态、额度（套餐加额外词元，带进度条）、快捷入口
- 网页页：原生工具栏（后退/前进/刷新/分享/在 Safari 打开）
- 多账号：每个账号的登录 Cookie 和聊天记录单独存档，设置页
  一键切换不用重新登录（iOS 16 没有独立数据仓，用 Cookie
  存档恢复实现隔离，同一时间一个账号在线）
- 热更新：启动自动检查 GitHub Releases 的 .tipa 新版，
  跳转巨魔商店下载安装（workflow 需发布 Release，见
  .github/workflows/build-ipa.yml）
- 面容 ID 解锁、回复完成本地通知、诊断信息复制
- 设置页：账号切换、外观主题、桌面版网页切换、清缓存、退出登录
- 额度与聊天脚本移植自开源项目 muse-switcher（MIT），见
  LICENSE-MIT-muse-switcher.txt
- App 图标在编译时从 App Store 下载官方图标，内嵌在浅色底上
  生成（自用），仓库里不提交图标二进制

## 方式一：GitHub 云编译（不需要 Mac）

1. 在 GitHub 新建一个仓库（私有即可）。
2. 把本目录的全部内容上传到仓库根目录。
   注意 `.github` 是隐藏目录，上传时别漏掉。
3. 打开仓库的 **Actions** 页，选 **Build unsigned IPA (iOS 16)**，
   点 **Run workflow**。
4. 编译完成后，在该次运行页面底部下载 **MuseShell-unsigned-ipa**。
   下载的是一个 zip，解压得到 `MuseShell-unsigned.ipa`。
5. 把 IPA 传到 iPhone（隔空投送或存到「文件」），
   用 TrollStore 打开安装。

之后每次往 `main` 分支推送代码也会自动编译。

## 方式二：Mac 本地编译

需要 Xcode。在本目录运行：

```bash
bash build-ipa.sh
```

产物在 `dist/MuseShell-unsigned.ipa`，用巨魔安装。

也可以直接用 Xcode 打开 `MuseShell.xcodeproj`，
选自己的 Apple ID 签名装到手机上（免费账号 7 天过期，
不如巨魔方便）。

## 局限

- 没有原生推送通知、桌面小组件、设备配对（健康数据等），
  审批提醒不会以通知形式到达，需要打开 App 看。
- 单账号。iOS 16 没有按标识隔离的 WebView 数据存储，
  做不了多账号切换。
- 本质是网页版套壳，界面和功能以 muse.ai 网页版为准。
- 如果第三方登录在 WebView 里弹窗异常，
  优先用邮箱验证码或 Meta 账号登录。

## 安全说明

- 源码只有三个 Swift 文件，只加载 muse.ai，
  不导出、不上传 Cookie，可以自己逐行检查。
- 不要安装别人编译的同名 IPA，登录凭证在里面。
- Bundle ID 是 `com.personal.museshell`，可以自行修改，
  改了之后巨魔会当作新 App 安装，登录状态不保留。
