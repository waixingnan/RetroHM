/**
 * libretrohost.so 类型声明
 * 描述 NAPI 桥接层导出的宿主控制接口，供 ArkTS 侧 import 使用。
 */

/** CoreInfo —— 内置核心描述（原生侧静态注册表条目） */
export interface CoreInfo {
  /** 核心唯一标识（gambatte/fceumm/snes9x/gplusgx） */
  id: string;
  /** 展示名称，如 "Gambatte (GB/GBC)" */
  name: string;
  /** 核心动态库文件名 */
  lib: string;
  /** 支持的 ROM 扩展名，竖线分隔 */
  extensions: string;
}

/** 初始化宿主（持久化目录），页面加载时调用一次 */
export const init: (filesDir: string) => boolean;

/** 获取内置核心清单 */
export const listCores: () => Array<CoreInfo>;

/** 动态加载指定核心 */
export const loadCore: (coreId: string) => boolean;

/** 加载 ROM 文件（失败抛错，message 为原因） */
export const loadRom: (romPath: string) => boolean;

/** 启动运行循环线程 */
export const start: () => boolean;

/** 停止对局：join 运行线程、落盘 SRAM、卸载对局 */
export const stop: () => boolean;

/** 暂停模拟（保留画面） */
export const pause: () => boolean;

/** 恢复模拟 */
export const resume: () => boolean;

/** 设置手柄按键位掩码（libretro JOYPAD 位序） */
export const setInput: (mask: number) => boolean;

/**
 * 设置画面显示参数（下一帧实时生效）。
 * @param screenScale 画面缩放倍数（0.6-1.5，越界由原生层夹紧）
 * @param ratioMode 比例模式：0 等比（核心原始比例）、1 4:3、2 16:9、3 拉伸铺满
 */
export const setDisplay: (screenScale: number, ratioMode: number) => boolean;

/**
 * 设置画面滤镜（下一帧实时生效）。
 * @param filterId 滤镜编号：0 关闭、1 扫描线、2 CRT、3 点阵
 * @param intensity 滤镜强度（0.05-1.0，越界由原生层夹紧）
 */
export const setScreenFilter: (filterId: number, intensity: number) => boolean;

/**
 * 设置纹理过滤（下一帧实时生效，仅 GPU 渲染路径；CPU 回退路径恒为最近邻）。
 * @param linear true 双线性平滑（柔化像素边缘）、false 最近邻（像素风，默认）
 */
export const setTextureFilter: (linear: boolean) => boolean;
/**
 * 把当前游戏画面保存为 PNG（存档快照，用于存档弹窗缩略图）。
 * 渲染线程下一帧完成写入；游戏未运行时调用无效果。
 * @param path 目标 PNG 路径（应用沙箱绝对路径）
 */
export const captureGameFrame: (path: string) => boolean;

/** 获取当前实测帧率（RunLoop 每秒统计一次；未运行为 0） */
export const getFps: () => number;

/** 即时存档到槽位 slot（0-2，失败抛错） */
export const saveState: (slot: number) => boolean;

/** 从槽位 slot 读档（0-2，失败抛错） */
export const loadState: (slot: number) => boolean;

/**
 * 离线跑模拟核心截取 ROM 画面帧，生成 PNG 封面（网络封面不可用时的本地回退）。
 * 执行在后台线程，不阻塞 UI；游戏运行中会失败。
 * @param filesDir  应用沙箱 files 目录（核心 SYSTEM/SAVE 目录）
 * @param romPath   ROM 绝对路径
 * @param coreId    核心标识（gambatte/fceumm/snes9x/gplusgx）
 * @param frames    运行帧数（如 300 ≈ 5 秒游戏画面，多落在标题画面）
 * @param outPngPath 输出 PNG 路径
 */
export const extractRomFrame: (
  filesDir: string, romPath: string, coreId: string, frames: number, outPngPath: string
) => Promise<boolean>;
