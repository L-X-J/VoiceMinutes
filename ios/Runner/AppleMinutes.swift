import Flutter
import Foundation
import FoundationModels
import NaturalLanguage
import Observation
import UIKit

/// A request ID is scoped to one generation, never to a meeting. Only the
/// calling engine receives model output. Errors may contain input, so only
/// return fixed codes across the channel.
@MainActor
final class AppleMinutes {
  private var active: (id: String, task: Task<Void, Never>)?
  private var channel: FlutterMethodChannel?
  private var observing = false

  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "vm/apple_minutes", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      self?.handle(call, result: reply)
    }
  }

  // Observe only the system model, without opening a session or reading a
  // meeting. Observation fires once; the next query registers again.
  private func availability() -> String {
    guard #available(iOS 26.0, *) else { return "os" }
    let status = { OnDeviceModel.unavailableReason(.default)?.rawValue ?? "available" }
    if observing { return status() }
    observing = true
    return withObservationTracking(status) { [weak self] in
      Task { @MainActor in
        self?.observing = false
        self?.channel?.invokeMethod("availabilityChanged", arguments: nil)
      }
    }
  }

  // Called only from the diagnostics dialog. Read the model status once so
  // the reported reason and the language check describe the same observation.
  private func diagnostics() -> [String: Any] {
    let info = Bundle.main.infoDictionary
    var report: [String: Any] = [
      "status": availability(),
      "appVersion": info?["CFBundleShortVersionString"] as? String ?? "unknown",
      "build": info?["CFBundleVersion"] as? String ?? "unknown",
      "iOS": UIDevice.current.systemVersion,
      "language": Locale.preferredLanguages.first ?? "unknown",
    ]
    if #available(iOS 16.0, *) {
      report["region"] = Locale.current.region?.identifier
    } else {
      report["region"] = Locale.current.regionCode
    }
    #if targetEnvironment(simulator)
    report["model"] = "simulator"
    #else
    // Product type shared by the entire model, never the device name or ID.
    var system = utsname()
    if uname(&system) == 0 {
      report["model"] = withUnsafeBytes(of: &system.machine) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
    }
    #endif
    if #available(iOS 18.2, *) {
      // UIKit reports support, independent of Foundation Models eligibility.
      report["writingToolsSupported"] = UIWritingToolsCoordinator.isWritingToolsAvailable
    }
    return report
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "diagnostics" {
      result(diagnostics())
      return
    }
    if call.method == "availability" {
      result(availability())
      return
    }
    guard let args = call.arguments as? [String: Any], let id = args["id"] as? String else {
      result(FlutterError(code: "invalid", message: nil, details: nil))
      return
    }
    if call.method == "cancel" {
      if active?.id == id { active?.task.cancel() }
      result(nil)
      return
    }
    guard #available(iOS 26.0, *) else {
      result(FlutterError(code: "os", message: nil, details: nil))
      return
    }
    guard active == nil else {
      result(FlutterError(code: "busy", message: nil, details: nil))
      return
    }
    let task = Task {
      defer { active = nil }
      do {
        try Task.checkCancellation()
        let value = try await OnDeviceModel.run(call.method, args)
        try Task.checkCancellation()
        result(value)
      } catch {
        let code = Task.isCancelled ? "cancelled" : OnDeviceModel.code(for: error)
        result(FlutterError(code: code, message: nil, details: nil))
      }
    }
    active = (id, task)
  }
}

@available(iOS 26.0, *)
private enum OnDeviceModel {
  enum Failure: String, Error {
    case device, disabled, notReady, language, instructions, context, invalid, unavailable
  }

  static func unavailableReason(_ model: SystemLanguageModel) -> Failure? {
    switch model.availability {
    case .available:
      return model.supportsLocale(Locale(identifier: "zh-Hans")) ? nil : .language
    case .unavailable(let reason):
      switch reason {
      case .deviceNotEligible: return .device
      case .appleIntelligenceNotEnabled: return .disabled
      case .modelNotReady: return .notReady
      @unknown default: return .unavailable
      }
    }
  }

  static func run(_ method: String, _ args: [String: Any]) async throws -> Any {
    let model = SystemLanguageModel.default
    if let reason = unavailableReason(model) { throw reason }
    guard let text = args["text"] as? String else { throw Failure.invalid }
    switch method {
    case "prepare":
      guard let rules = args["rules"] as? [String] else { throw Failure.invalid }
      // The transcript has no language field. Detect speech without timestamps
      // or speaker labels. Very short utterances may have no dominant language.
      if let language = NLLanguageRecognizer.dominantLanguage(for: text),
         language != .undetermined,
         !model.supportsLocale(Locale(identifier: language.rawValue)) {
        throw Failure.language
      }
      return try await budget(model, rules, text)
    case "respond":
      guard let rules = args["instructions"] as? String,
            let limit = args["tokens"] as? Int else { throw Failure.invalid }
      #if compiler(>=6.3)
      if #available(iOS 26.4, *), try await model.tokenCount(for: Prompt(text)) > limit {
        throw Failure.context
      }
      #endif
      try Task.checkCancellation()
      // A fresh session prevents previous speakers and intermediate results
      // from consuming the next request's context.
      let session = LanguageModelSession(model: model, instructions: Instructions(rules))
      let response = try await session.respond(to: Prompt(text))
      return response.content
    default: throw Failure.invalid
    }
  }

  private static func budget(
    _ model: SystemLanguageModel, _ rules: [String], _ text: String
  ) async throws -> [String: Int] {
    // Xcode 26.0–26.3 predates the back-deployed contextSize accessor.
    #if compiler(>=6.3)
    let window = model.contextSize
    #else
    let window = 4096
    #endif
    // Before tokenCount, pessimistically charge one token per instruction
    // byte and allow extra space for multi-token characters in the input.
    var overhead = rules.map { $0.utf8.count }.max() ?? 0
    var unitsPerToken = 0.7
    #if compiler(>=6.3)
    if #available(iOS 26.4, *) {
      overhead = 0
      for rule in rules {
        try Task.checkCancellation()
        let count = try await model.tokenCount(for: Instructions(rule))
        overhead = max(overhead, count)
      }
      // Estimate the packing size in Dart UTF-16 units. Check the actual
      // prompt, including metadata, again before every inference.
      let sample = String(text.prefix(2048))
      if sample.utf16.count >= 128 {
        let count = try await model.tokenCount(for: Prompt(sample))
        unitsPerToken = min(4, Double(sample.utf16.count) / Double(max(1, count)))
      }
    }
    #endif
    // Leave a quarter for the response and a margin for session framing.
    // A hard output cap could silently cut off a decision.
    let tokens = window - window / 4 - 128 - overhead
    guard tokens >= 256 else { throw Failure.instructions }
    return ["tokens": tokens, "units": Int(Double(tokens) * unitsPerToken)]
  }

  static func code(for error: Error) -> String {
    if let failure = error as? Failure { return failure.rawValue }
    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
      if error is SystemLanguageModel.Error { return "notReady" }
      if let error = error as? LanguageModelError {
        switch error {
        case .contextSizeExceeded: return "context"
        case .unsupportedLanguageOrLocale: return "language"
        case .rateLimited: return "busy"
        case .guardrailViolation, .refusal: return "refused"
        default: return "failed"
        }
      }
    }
    #endif
    if let error = error as? LanguageModelSession.GenerationError {
      switch error {
      case .exceededContextWindowSize: return "context"
      case .assetsUnavailable: return "notReady"
      case .unsupportedLanguageOrLocale: return "language"
      case .rateLimited, .concurrentRequests: return "busy"
      case .guardrailViolation, .refusal: return "refused"
      default: break
      }
    }
    return "failed"
  }
}
