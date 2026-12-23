import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct OfflineModelActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    var state: String
    var file: String
    var bytes: Int64
    var total: Int64
    var progress: Double
    var updated: Date

    var fraction: Double {
      if state == "extracting" || state == "checking" { return min(1, max(0, progress)) }
      return total > 0 ? min(1, max(0, Double(bytes) / Double(total))) : 0
    }

    var label: String {
      switch state {
      case "waitingWifi": return "等待 Wi-Fi"
      case "waitingNetwork": return "等待可用网络"
      case "queued": return "等待系统开始下载"
      case "retrying": return "正在重试下载"
      case "switching": return "正在切换备用下载源"
      case "verifying": return "正在校验模型包"
      case "downloaded": return "文件已下载，等待准备"
      case "extracting": return "正在解压离线模型"
      case "checking": return "正在检查模型文件"
      case "ready": return "离线转写已就绪"
      case "failed": return "模型准备未完成，请打开应用"
      case "cancelled": return "模型下载已取消"
      default: return "正在下载离线模型"
      }
    }
  }

  let transfer: String
  let version: String
}
