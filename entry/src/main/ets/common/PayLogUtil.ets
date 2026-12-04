/*
 * common/PayLogUtil.ets —— 支付日志管理
 * 职责：
 *   1. 支付关键节点日志持久化（files/pay_log.txt，含时间戳）；
 *      日志中的订单号（purchaseOrderId）可在 AGC「我的报表 → 支付报表」核对真实付款情况；
 *   2. 供设置页「导出支付日志」读取/判断日志文件是否存在。
 */

import { fileIo as fs } from '@kit.CoreFileKit';

/** 日志文件大小上限（超过时清空重写，防止无限增长） */
const PAY_LOG_MAX_SIZE: number = 1024 * 1024;

/** 支付日志文件路径 */
export function payLogPath(filesDir: string): string {
  return `${filesDir}/pay_log.txt`;
}

/** 是否已产生支付日志 */
export function hasPayLog(filesDir: string): boolean {
  return fs.accessSync(payLogPath(filesDir));
}

/** 追加一条支付日志（带时间戳；写入失败不影响主流程） */
export function appendPayLog(filesDir: string, message: string): void {
  const path = payLogPath(filesDir);
  try {
    // 超过上限时清空重写（支付日志量极小，正常不会触发）
    if (fs.accessSync(path) && fs.statSync(path).size > PAY_LOG_MAX_SIZE) {
      fs.unlinkSync(path);
    }
    const line = `[${formatLogTime(new Date())}] [PAY] ${message}\n`;
    const file = fs.openSync(path,
      fs.OpenMode.READ_WRITE | fs.OpenMode.APPEND | fs.OpenMode.CREATE);
    try {
      fs.writeSync(file.fd, line);
    } finally {
      fs.closeSync(file);
    }
  } catch (error) {
    // 日志写入失败时静默，不干扰支付主流程
  }
}

/** 格式化本地时间：YYYY-MM-DD HH:mm:ss */
function formatLogTime(now: Date): string {
  const pad2 = (n: number): string => n < 10 ? `0${n}` : `${n}`;
  const date = `${now.getFullYear()}-${pad2(now.getMonth() + 1)}-${pad2(now.getDate())}`;
  const time = `${pad2(now.getHours())}:${pad2(now.getMinutes())}:${pad2(now.getSeconds())}`;
  return `${date} ${time}`;
}
