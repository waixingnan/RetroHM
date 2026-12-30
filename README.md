# RetroHM（拾光模拟器）

HarmonyOS 本地复古游戏模拟器，基于 libretro 核心，所有游戏、存档与设置数据均保存在设备本地。

## 支持平台

| 平台 | 核心 | 扩展名 |
|---|---|---|
| GB / GBC | Gambatte | gb gbc dmg sgb |
| FC / NES / FDS | FCEUmm | nes fds unf unif qd |
| GBA | mGBA | gba |

## 功能

- 本地导入 ROM，按平台自动分类
- 虚拟手柄、按键布局自定义（全局 / 每游戏）
- 即时存档（10 槽）、自动存读档、存档槽重命名
- 游戏封面获取与本地缓存、封面主色渐变详情页
- 简体中文 / 繁体中文 / English 界面，默认跟随系统
- 深色 / 浅色 / 跟随系统主题

## 构建

环境：DevEco Studio 6.x / HarmonyOS SDK API 23。

首次构建前，请将 `build-profile.template.json5` 复制为 `build-profile.json5`，并在 DevEco Studio 中配置本机签名证书（仓库不包含任何签名证书与密钥）。

```bash
# 构建 HAP
devecocli build

# 安装到已连接设备
devecocli run --skip-build
```

原生核心位于 `entry/src/main/cpp/cores/`，通过 CMake 编译为独立动态库。

## 许可证

本项目整体以 **GNU General Public License v3.0** 发布，全文见 [LICENSE](LICENSE)。

内置模拟器核心遵循各自许可证：

| 核心 | 许可证 |
|---|---|
| Gambatte | GPL-2.0-only |
| FCEUmm | GPL-2.0-or-later |
| mGBA | MPL-2.0 |

详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 源码

完整源码、核心构建脚本与编译说明随每个发布版本提供：

- 仓库地址：`https://github.com/waixingnan/RetroHM`

## 数据与隐私

- 应用不申请 INTERNET 权限，ROM、存档、设置、封面缓存均保存在应用沙箱内
- 会员购买与恢复通过华为应用内支付（IAP）完成，涉及华为账号与交易记录，由华为提供服务
- 卸载应用即清除全部本地数据
- 隐私声明：https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2095077694835315968

## 免责声明

本项目仅用于运行用户自行合法拥有的游戏 ROM，不提供任何游戏内容。
