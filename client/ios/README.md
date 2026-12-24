# Alxa iOS 客户端

[Alxa](https://github.com/iLuxb/Alxa) 的原生 iOS 客户端，
本质是一个应用商店：订阅官方源、推荐源和第三方源合并成一个商店
浏览、安装，添加 GitHub 仓库追踪 Release 更新。全程在手机上完成，
不需要部署任何服务；常开自动管理源是并行项目
[AltBridge-docker](https://github.com/iLuxb/AltBridge-docker)。

生成自己的源是辅助功能：收录的仓库组成「我的源」，需要时可发布到
自己的 GitHub 仓库或 Gist，供 SideStore / AltStore 等其他客户端订阅。

## 功能

- **商店**：App Store 风格列表，胶囊切换全部 / 我的源 / 每个订阅源，
  最近更新卡片、搜索、排序、分类、详情与版本历史、更新说明一键翻译；
  获取按钮环形下载进度（点按暂停/取消），下载前一键导入 LCSign，
  下载后系统分享
- **更新监控**：首页左上角入口带可更新角标，集中看追踪应用的
  已装版本 → 最新版本
- **发现 / 入站添加**：搜索带出 GitHub 上带 IPA Release 的项目一键
  加入；支持 `alxa://add`、粘贴识别源地址/仓库/直链、网页嗅探
- **下载库**：断点续传、SHA256 校验、真实解析 IPA 名称/版本/Bundle ID
- **源**：「我的源」+「订阅的源」；添加仓库 / 外部源 / 推荐源 / 批量
  导入，排序、删除、导入导出、配置备份恢复；「发布我的源」健康检查后
  发布到 GitHub 仓库或 Gist，源地址、二维码、分享
- **我的**：GitHub 拉取 Token（只存钥匙串，未配置时会提示建议配置）、
  使用引导重看、关于
- **自更新**：启动自动检查，居中弹窗看版本与更新内容；下载前可导入
  LCSign，下载后在弹窗内系统分享
- 镜像加速、订阅源 news 动态合并展示

原生 UIKit，iOS 16+，iPhone / iPad，iOS 26 自动使用原生 Liquid Glass；
桌面图标与启动画面适配浅色 / 深色（及色调）模式。

## 构建

- Xcode 打开 `AltBridge.xcodeproj` 直接构建（无第三方依赖）
- 无 Mac 时可用仓库的 GitHub Actions 工作流（手动触发）构建未签名 IPA，
  或本地交叉编译脚本 `build-ipa.sh`（需 iPhoneOS SDK 与 ld64.lld / rcodesign）
- 产物 `Alxa.ipa` 未签名，用 SideStore / AltStore / Gnoix 等自签工具重签安装

## 结构

```
AltBridge/
  ABBrowseViewController    商店（列表 / 搜索 / 发现 / 动态）
  ABAppDetailViewController 应用详情与版本历史
  ABReposViewController     源（我的源 / 订阅的源）
  ABSettingsViewController  我的
  ABFormViewController      表单页
  ABLocalSource             直连 GitHub Release + 订阅源，本地拼源
  ABLocalPublish            发布我的源（仓库 / Gist、健康检查、二维码）
  ABUpdateMonitor           更新监控
  ABDiscovery               GitHub 发现 / 热门
  ABInbound                 alxa://add、粘贴识别、直链追踪
  ABDownloadLibrary         下载库（断点续传 / SHA256 / IPA 解析）
  ABMirror                  镜像加速
  ABTranslation             更新说明一键翻译
  ABConfigBackup            配置备份恢复
  ABMarkdown                Markdown 渲染
  ABImageLoader             图标 / 图片加载
  ABModels                  源 / 应用 / 版本数据模型
  ABStore                   收录与订阅存储、钥匙串 Token
  ABComponents              应用行、仓库行、LCSign 导入、分享 IPA、推荐源
  ABTheme                   主题、图标加载、Toast、空状态
```
