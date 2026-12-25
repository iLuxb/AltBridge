<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="client/ios/AltBridge/Assets.xcassets/AppIcon.appiconset/icon-dark.png">
    <img src="client/ios/AltBridge/Assets.xcassets/AppIcon.appiconset/icon-light.png" alt="Alxa 图标" width="128" height="128">
  </picture>
</p>

<h1 align="center">Alxa</h1>

<p align="center">
  <a href="https://github.com/iLuxb/Alxa/releases/latest"><img src="https://img.shields.io/github/v/release/iLuxb/Alxa?label=Release&color=blue" alt="最新 Release"></a>
  <img src="https://img.shields.io/badge/Platform-iOS-black?logo=apple&logoColor=white" alt="平台 iOS">
  <img src="https://img.shields.io/badge/iOS-16%2B-007AFF?logo=apple&logoColor=white" alt="支持 iOS 16+">
  <a href="https://github.com/iLuxb/Alxa/blob/main/LICENSE"><img src="https://img.shields.io/badge/License-AGPL_v3-blue.svg" alt="License: AGPL v3"></a>
  <a href="https://github.com/iLuxb/Alxa/releases"><img src="https://img.shields.io/github/downloads/iLuxb/Alxa/total?label=Downloads&color=purple" alt="总下载量"></a>
</p>

<p align="center"><strong>iOS 应用源商店：订阅别人的源逛商店，追踪 GitHub Release 更新。</strong></p>

<p align="center"><a href="https://alxa-store.pages.dev">官网 alxa-store.pages.dev</a></p>

订阅官方源、推荐源和第三方源，合并成一个商店浏览、下载；
添加 GitHub 仓库即可追踪它的 IPA Release。全程在手机上完成，无需部署服务。
收录的仓库还能生成自己的源，发布后供 SideStore / AltStore 等客户端订阅（可选）。

## 下载

[下载最新版 Alxa.ipa](https://github.com/iLuxb/Alxa/releases/latest/download/Alxa.ipa)
（未签名，用 SideStore / AltStore / Gnoix 等自签工具重签安装；只保留最新版）

## 官方源

```
https://raw.githubusercontent.com/iLuxb/Alxa/main/source.json
```

一键订阅：[SideStore](sidestore://source?url=https%3A%2F%2Fraw.githubusercontent.com%2FiLuxb%2FAlxa%2Fmain%2Fsource.json) · [AltStore](altstore://source?url=https%3A%2F%2Fraw.githubusercontent.com%2FiLuxb%2FAlxa%2Fmain%2Fsource.json)

官方源由 GitHub Actions 自动重建；在 Alxa 里刷新时还会直查最新 Release，先看到新版。

## 快速开始

1. 安装后按引导订阅推荐源，应用合并进商店。
2. 在「源」里添加关心的 GitHub 仓库（`owner/repo`）追更新，或粘贴外部源地址订阅。
3. 需要自己的源时，在「源 → 我的源 → 发布我的源」发布到 GitHub 仓库或 Gist。

## 功能

原生 UIKit，iOS 16+，商店 / 源 / 我的三个标签页。

### 商店与获取

- 按源筛选、搜索、最近更新、收藏；版本历史可获取任意版本，详情展示权限与隐私（源提供时）；更新说明一键翻译。
- 获取按钮显示环形下载进度；下载前可导入 LCSign（可选镜像或原始链接），也可下载到本地后系统分享。
- 下载支持断点续传、速度显示、批量暂停/继续、下载中切换加速节点。

### 更新与发现

- 更新监控集中看已装/已下载版本与最新版本；首页「可更新」筛选，监控页一键全部更新。
- 搜索 GitHub 上带 IPA 的项目；支持 `alxa://add`、粘贴识别源/仓库/直链。
- 启动和回前台检查 Alxa 新版，弹窗内完成更新。

### 源管理

- 订阅源可启用/停用、加备注名，显示同步状态与失败原因；内置 10 个推荐源；配置可备份恢复。
- GitHub 下载可走镜像加速，失败自动回退直连。

## GitHub Token

匿名拉取限额 60 次/小时，配置拉取 Token 后为 5000 次/小时，未配置时客户端会提示。
发布自己的源另需发布 Token。两个 Token 都只存设备钥匙串，获取指引在应用内。

## 仓库结构

```
client/ios/            iOS 客户端源码（见 client/ios/README.md）
source.json            官方源（Actions 自动重建）
source-config.json     官方源收录清单
scripts/               官方源生成脚本
icons/                 官方源图标
recommendations.json   远程推荐源列表
featured-sources.json  远程精选源列表
.github/workflows/     iOS 构建（手动）与官方源重建
```

## 相关项目

- [Alxa-docker](https://github.com/iLuxb/Alxa-docker)：常开服务端，自动管理源、IPA 备份、镜像加速（镜像 `iluxb/alxa-server`）。
- [Alxa-GnoixPlugin](https://github.com/iLuxb/Alxa-GnoixPlugin)：Gnoix 插件 Alxa Store（闭源分发），在 Gnoix 插件源里订阅 `https://alxa-plugin.pages.dev/index.json（备用：https://raw.githubusercontent.com/iLuxb/Alxa-GnoixPlugin/main/index.json）` 即可安装更新。

## 许可证

本项目以 [GNU Affero General Public License v3.0](LICENSE) 开源。
