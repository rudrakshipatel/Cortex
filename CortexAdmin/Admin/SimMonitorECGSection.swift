import SwiftUI

/// What the live monitor's ECG shows in this case (`truth.monitor_ecg`), with a preview of
/// exactly what players see. It edits the case JSON above, so Save saves it.
struct SimMonitorECGSection: View {
    @Binding var text: String
    @State private var ecg = ECGPattern()
    @State private var finding = ""
    @State private var isSet = false
    @State private var hr = 80.0

    /// Worked out from the text itself: a section that starts empty never appears, so it would never be read.
    private var isCase: Bool { object?["truth"] is [String: Any] }

    var body: some View {
        Group {
            if isCase {
                Section {
                    Toggle("Set the monitor's ECG", isOn: $isSet)
                    if isSet { fields }
                } header: {
                    Text("Monitor ECG")
                } footer: {
                    Text(isSet
                         ? "Players see this trace on the live monitor from the start of the case. Choose the lead where the finding is seen (V3 for an anterior STEMI, II for an inferior one). The description is for you; players never see it. Save the case to keep changes."
                         : "Off: the monitor follows the case's written ECG result. Turn it on to choose exactly what it shows.")
                }
            }
        }
        .onAppear(perform: read)
        .onChange(of: text) { read() }
        .onChange(of: ecg) { write() }
        .onChange(of: finding) { write() }
        .onChange(of: isSet) { write() }
    }

    @ViewBuilder private var fields: some View {
        MonitorECGPreview(ecg: ecg, hr: hr).listRowInsets(EdgeInsets())
        TextField("What it shows, e.g. ST elevation in V1–V4", text: $finding, axis: .vertical)
        Picker("Lead shown", selection: $ecg.lead) { ForEach(ECGPattern.leads, id: \.self) { Text($0).tag($0) } }
        Picker("Rhythm", selection: $ecg.rhythm) { ForEach(ECGPattern.Rhythm.allCases, id: \.self) { Text(Self.name($0.rawValue)).tag($0) } }
        Stepper(value: $ecg.stMm, in: -5...6, step: 0.5) {
            Text(ecg.stMm == 0 ? "ST segment: normal" : "ST \(ecg.stMm > 0 ? "elevation" : "depression"): \(abs(ecg.stMm).formatted()) mm")
        }
        if ecg.stMm > 0 { Toggle("Concave (saddle-shaped) ST", isOn: $ecg.concaveSt) }
        Picker("T wave", selection: $ecg.tWave) {
            Text("Usual for the lead").tag(ECGPattern.TWave?.none)
            ForEach(ECGPattern.TWave.allCases, id: \.self) { Text(Self.name($0.rawValue)).tag(ECGPattern.TWave?.some($0)) }
        }
        DisclosureGroup("Other findings (\(ecg.signs.count))") {
            ForEach(ECGPattern.Sign.allCases, id: \.self) { sign in
                Toggle(Self.name(sign.rawValue), isOn: Binding(
                    get: { ecg.signs.contains(sign) },
                    set: { if $0 { ecg.signs.insert(sign) } else { ecg.signs.remove(sign) } }))
            }
        }
        interval("PR interval", $ecg.prMs)
        interval("QRS duration", $ecg.qrsMs)
        interval("QTc", $ecg.qtcMs)
    }

    private func interval(_ label: String, _ value: Binding<Double?>) -> some View {
        LabeledContent(label) {
            HStack(spacing: 4) {
                TextField("normal", value: value, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                Text("ms").foregroundStyle(.secondary)
            }
        }
    }

    private static func name(_ raw: String) -> String {
        ["afib": "Atrial fibrillation", "flutter": "Atrial flutter", "svt": "SVT", "vt": "Ventricular tachycardia",
         "torsades": "Torsades de pointes", "vf": "Ventricular fibrillation", "paced": "Paced (ventricular)",
         "mobitz1": "Second-degree block, Mobitz I", "mobitz2": "Second-degree block, Mobitz II", "complete_block": "Complete heart block",
         "q_waves": "Pathological Q waves", "rbbb": "Right bundle branch block", "lbbb": "Left bundle branch block",
         "lvh": "Left ventricular hypertrophy", "rvh": "Right ventricular hypertrophy", "low_voltage": "Low voltage",
         "pr_depression": "PR depression", "flat_p": "Flat P waves", "tall_p": "Tall P waves", "delta_wave": "Delta wave (WPW)",
         "u_wave": "U waves", "osborn_wave": "Osborn (J) waves", "ectopic_beats": "Ventricular ectopic beats"][raw]
            ?? raw.replacingOccurrences(of: "_", with: " ").capitalized
    }

    // MARK: The case JSON

    private var object: [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] }

    private func read() {
        guard let truth = object?["truth"] as? [String: Any] else { return }
        let saved = truth["monitor_ecg"] as? [String: Any]
        let pattern = ECGPattern(saved), words = saved?["finding"] as? String ?? ""
        let vitals = truth["vital_signs"] as? [String: Any] ?? [:]
        let rate = (vitals["HR"] ?? vitals["Pulse"]).flatMap { "\($0)".firstMatch(of: /\d+/).flatMap { Double($0.output) } }
        hr = rate ?? 80
        if isSet != (saved != nil) { isSet = saved != nil }
        guard saved != nil else { return }
        if ecg != pattern { ecg = pattern }
        if finding != words { finding = words }
    }

    private func write() {
        guard var c = object, var truth = c["truth"] as? [String: Any] else { return }
        let saved = truth["monitor_ecg"] as? [String: Any]
        if isSet {
            if let saved, ECGPattern(saved) == ecg, saved["finding"] as? String ?? "" == finding { return }
            truth["monitor_ecg"] = ecg.dict.merging(finding.isEmpty ? [:] : ["finding": finding]) { $1 }
        } else {
            if saved == nil { return }
            truth["monitor_ecg"] = nil
        }
        c["truth"] = truth
        if let d = try? JSONSerialization.data(withJSONObject: c, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           let s = String(data: d, encoding: .utf8) { text = s }
    }
}

/// The monitor's ECG strip on its paper, moving as players see it.
private struct MonitorECGPreview: View {
    let ecg: ECGPattern
    let hr: Double
    @State private var signal = MonitorSignal()

    var body: some View {
        let frame = signal.frame(for: ecg)
        VStack(alignment: .leading, spacing: 6) {
            Text(frame.label(ecg.lead)).font(.system(size: 10, weight: .bold)).kerning(1).foregroundStyle(CX.inkFixed.opacity(0.55))
                .padding(.horizontal, 14).padding(.top, 12)
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                MonitorTrace(signal: signal, ecg: ecg, hr: hr, rr: 16, color: CX.inkFixed,
                             now: timeline.date.timeIntervalSinceReferenceDate, mmPerSecond: 25, step: 0.5) { t, _ in frame.y(signal.ecg(at: t)) }
            }
            .frame(height: frame.height)
            .background(PaperGrid(color: CX.tomato))
        }
        .background(Color(hex: 0xFBF4EA))
        .accessibilityHidden(true)
    }
}
