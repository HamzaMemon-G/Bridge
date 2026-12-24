import Darwin
import SwiftUI
import UniformTypeIdentifiers

private func workerPolicyLabel() -> String {
  switch delivery_status() {
  case 1: return "Deadline accepted"
  case 2: return "Standard • streams, rate conversion or MIDI"
  case 3: return "Standard • deadline unavailable"
  case 4: return "Standard • workload limit reached"
  case 5: return "Priority reset failed • restart audio"
  default: return "Standard"
  }
}
private func workerWakeMS() -> Double {
  var tb = mach_timebase_info_data_t()
  mach_timebase_info(&tb)
  return Double(wake_peak_ticks()) * Double(tb.numer) / Double(tb.denom) / 1e6
}

// Intentionally whitelist numerical counters and built-in labels. Keep device names,
// endpoint addresses, stream names and other user-entered data out of the report.
struct StreamReport: Codable, Equatable, Identifiable {
  let id: Int
  let channel, format: String
  let sampleRateHz, networkQuality: Int
  let packetFrames: Int?
  let filterDelayMS: Double
  let packets, missing, lateOrFailed: UInt32
  let receiveGaps, peakSendFrames: UInt32?
  let shortfallFrames, recoveryFrames, longestPacketIntervalUS: UInt32?
  init(_ i: Int, _ s: SceneData, _ m: Mode) {
    id = i
    let rx = isInput(i)
    let wire = s[wire: i]
    sampleRateHz = wire.hz(s.rate)
    networkQuality = wire.quality < 0 ? (rx ? s.nq : s.quality) : wire.quality
    packetFrames = rx ? nil : wire.packetFrames(s.quality)
    filterDelayMS = wire.filterMS(s.rate, receive: rx)
    channel = rx ? "RX " + labels[i] : "TX " + m.name(masters.firstIndex(of: i) ?? 0)
    format = rx ? Wire.received(i) : s[wire: i].txLabel
    packets = stream_stat(UInt(i), 0)
    missing = stream_stat(UInt(i), 1)
    lateOrFailed = stream_stat(UInt(i), 2)
    let count = stream_stat(UInt(i), 3)
    receiveGaps = rx ? count : nil
    shortfallFrames = rx ? stream_stat(UInt(i), 4) : nil
    recoveryFrames = rx ? stream_stat(UInt(i), 5) : nil
    longestPacketIntervalUS = rx ? stream_stat(UInt(i), 6) : nil
    peakSendFrames = rx ? nil : count
  }
}
struct SessionReport: Codable, Equatable {
  let layout: String
  let sampleRateHz, requestedFrames, startupFrames: Int
  let blocks, overruns, longGaps, gapsAfterOverruns: UInt64
  let inputTimestampCount, skippedFrames, clockResets: UInt64
  let lastMS, peakMS, budgetMS, worstGapMS, longestPauseMS, peakWorkerWakeMS: Double
  let deviceUnderruns, networkUnderruns, addedFrames: UInt32
  let deliveryPolicy: String
  let liveStripFrames, liveBusFrames, stripUpdates, busUpdates: UInt32?
  let streams: [StreamReport]
  var onTimeGaps: UInt64 { longGaps - min(gapsAfterOverruns, longGaps) }
  init(_ s: SceneData, _ m: Mode) {
    layout = m.title
    sampleRateHz = s.rate
    requestedFrames = s.buffer
    startupFrames = s.startupFrames
    blocks = renderMetric(11)
    lastMS = Double(renderMetric(0)) / 1e6
    peakMS = Double(renderMetric(1)) / 1e6
    budgetMS = Double(renderMetric(2)) / 1e6
    overruns = renderMetric(3)
    longGaps = renderMetric(4)
    worstGapMS = Double(renderMetric(5)) / 1e6
    skippedFrames = renderMetric(6)
    clockResets = renderMetric(7)
    inputTimestampCount = renderMetric(8)
    gapsAfterOverruns = renderMetric(9)
    longestPauseMS = Double(renderMetric(10)) / 1e6
    networkUnderruns = traffic(4)
    let total = traffic(3)
    deviceUnderruns = total - min(total, networkUnderruns)
    addedFrames = m.outputs.map { reserve_added(UInt($0)) }.max() ?? 0
    deliveryPolicy = workerPolicyLabel()
    let tracking = s.alignmentMode > 0
    liveStripFrames = tracking ? unit_group_frames(0) : nil
    liveBusFrames = tracking ? unit_group_frames(1) : nil
    stripUpdates = tracking ? unit_group_updates(0) : nil
    busUpdates = tracking ? unit_group_updates(1) : nil
    peakWorkerWakeMS = workerWakeMS()
    streams = m.active.compactMap { i in
      guard !isInput(i) || s.devices[i] == "VBAN" else { return nil }
      let enabled = i == 0 ? s.receive : (i == 8 ? s.send : s[link: i].on)
      return enabled ? StreamReport(i, s, m) : nil
    }
  }
  func json() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }
}

struct MetricsView: View {
  let report: SessionReport
  let live: Bool
  @State private var failure = ""
  @State private var detail = false
  private func ms(_ value: Double) -> String { String(format: "%.3f ms", value) }
  private func save() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Bridge-Timing.json"
    panel.allowedContentTypes = [.json]
    panel.message =
      "Save mixer timing and packet counts. Audio, addresses and custom names are excluded."
    if panel.runModal() == .OK, let url = panel.url {
      do {
        try report.json().write(to: url, options: .atomic)
        failure = ""
      } catch { failure = error.localizedDescription }
    }
  }
  private func figure(_ title: String, _ value: String, _ warn: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Text(value).monospacedDigit().fontWeight(.medium)
        .foregroundStyle(warn ? Color.orange : Color.primary)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  var body: some View {
    let r = report
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text((live ? "Live" : "Last session") + "  ·  " + r.layout).font(.headline)
          Text(
            "\(r.sampleRateHz) Hz  ·  \(r.requestedFrames) frames requested  ·  \(r.blocks) callbacks"
          )
          .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        Spacer()
        Button("Save report…") { save() }
      }
      if !failure.isEmpty { Text(failure).foregroundStyle(.orange) }
      Divider()
      HStack {
        figure("Last render", ms(r.lastMS))
        figure("Peak render", ms(r.peakMS))
        figure("Block budget", ms(r.budgetMS))
        figure("Over budget", String(r.overruns), r.overruns > 0)
      }
      HStack {
        figure("Long intervals", String(r.longGaps), r.longGaps > 0)
        figure("Device underruns", String(r.deviceUnderruns), r.deviceUnderruns > 0)
        figure("VBAN underruns", String(r.networkUnderruns), r.networkUnderruns > 0)
        figure("Peak worker wake", ms(r.peakWorkerWakeMS))
      }
      DisclosureGroup("Callback details and reserve", isExpanded: $detail) {
        VStack(alignment: .leading, spacing: 6) {
          Text(
            "Long intervals exceed 1.5 blocks between callback starts. An overrun measures work within a callback. Neither alone proves a dropout."
          )
          if let a = r.liveStripFrames, let b = r.liveBusFrames {
            Text(
              "Live AU delay   Strips \(a) frames (\(r.stripUpdates ?? 0) changes)   Buses \(b) frames (\(r.busUpdates ?? 0) changes)"
            )
          }
          Text("After on-time work   \(r.onTimeGaps)     After overrun   \(r.gapsAfterOverruns)")
          Text(
            "Longest such interval   \(ms(r.worstGapMS))     Outside Main   \(ms(r.longestPauseMS))"
          )
          Text(
            r.inputTimestampCount == 0
              ? "Input timestamps unavailable"
              : "Skipped input frames   \(r.skippedFrames)     Clock resets   \(r.clockResets)")
          Text(
            "Playback reserve   \(r.startupFrames) startup frames     \(r.addedFrames) added frames"
          )
        }.font(.caption).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
      }
      Divider()
      HStack {
        Text("VBAN delivery").fontWeight(.medium)
        Spacer()
        Text(r.streams.isEmpty ? "No audio streams" : r.deliveryPolicy).foregroundStyle(.secondary)
      }
      if !r.streams.isEmpty { packets }
    }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
  }
  private var packets: some View {
    VStack(alignment: .leading, spacing: 10) {
      Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 8) {
        GridRow {
          Text("Stream").frame(maxWidth: .infinity, alignment: .leading)
          Text("Packets")
          Text("Missing")
          Text("Late / failed")
          Text("Gaps / frames")
        }.font(.caption).foregroundStyle(.secondary)
        ForEach(report.streams) { s in
          GridRow {
            VStack(alignment: .leading, spacing: 1) {
              Text(s.channel)
              Text(s.format + " · " + String(s.sampleRateHz) + " Hz").font(.caption)
                .foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(String(s.packets))
            Text(s.receiveGaps != nil ? String(s.missing) : "–")
            Text(String(s.lateOrFailed))
            Text(String(s.receiveGaps ?? s.peakSendFrames ?? 0))
          }
        }
      }.monospacedDigit()
      ForEach(report.streams.filter { $0.receiveGaps != nil }) { s in
        Text(
          s.channel
            + String(
              format:
                "   ·   Short %u frames   ·   Recovery %u frames   ·   Longest interval %.2f ms",
              s.shortfallFrames ?? 0, s.recoveryFrames ?? 0,
              Double(s.longestPacketIntervalUS ?? 0) / 1000)
        )
        .font(.caption).monospacedDigit()
      }
      Text(
        "RX shows missing sequence numbers, late or duplicate packets, and times the stream ran dry. TX shows socket errors and peak queued frames. Worker wake measures notification pickup, excluding network transit."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
  }
}
