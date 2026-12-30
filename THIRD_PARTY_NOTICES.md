# Third-party notices

RetroHM（拾光模拟器）以动态库形式集成以下模拟器核心。应用主体以 GNU GPL-3.0 许可发布，各核心仍遵循其自身许可证。

| 核心 | 平台 | 许可证 | 版权方 | 上游源码 |
|---|---|---|---|---|
| Gambatte | GB / GBC | GNU GPL-2.0（only） | Copyright (C) 2008–2022 by Sindre Aamås 及贡献者 | https://github.com/libgambatte/libgambatte |
| FCEUmm | FC / NES / FDS | GNU GPL-2.0-or-later | Copyright (C) FCEUmm / libretro 贡献者 | https://github.com/libretro/libretro-fceumm |
| mGBA | GBA | Mozilla Public License 2.0 | Copyright (C) 2013–2025 Jeffrey Pfau 及贡献者 | https://github.com/mgba-emu/mgba |

## 许可证组合说明

- 三个核心均以独立动态库（`.so`）形式随应用分发，通过 `dlopen` 加载，属于聚合（aggregation），各自保持原有许可证。
- 应用主体（ArkTS 界面、宿主层、资源）以 **GNU GPL-3.0** 许可发布，全文见项目根目录 `LICENSE`。
- mGBA 以 MPL-2.0 分发：本项目未修改其业务代码，仅调整编译选项；如修改 mGBA 源文件，修改部分需按 MPL-2.0 公开。
- Gambatte、FCEUmm 以 GPL 分发：分发应用时须同时提供对应源码及构建脚本。

## 源码获取

本应用的完整源码、原生核心构建脚本与编译说明随每个发布版本提供。

- 源码仓库：`https://github.com/waixingnan/RetroHM`
- 如无法访问代码托管平台，可通过应用「关于」页提供的联系方式索取与已发布版本完全一致的源码包。

## 商标说明

「RetroHM」「拾光模拟器」名称、品牌标识与原创图标美术资产不随上述代码许可证授权。
