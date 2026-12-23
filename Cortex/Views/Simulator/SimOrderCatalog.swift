import SwiftUI

// =============================================================================
// Simulator — "Place Orders" (Tests / Investigations). A searchable, categorised
// catalog matching the reference: top categories (Labs / Imaging / Antibiotics /
// Medications / Supportive care / Monitoring / Procedures), sub-filters, and a
// multi-select list with "Send N to the lab". Tests resolve through the
// deterministic Investigation Engine; drugs open the treat (infusion) form.
// The catalog is a comprehensive standard clinical set — extend freely.
// =============================================================================

struct SimOrderItem: Identifiable, Hashable {
    var id: String { category + "/" + name }
    let name: String
    let subtitle: String
    let category: String
    let sub: String
    let isDrug: Bool
    let cost: Int          // 1 = $, 2 = $$
    var key: String { name }
    init(_ name: String, _ subtitle: String, _ category: String, _ sub: String = "", drug: Bool = false, cost: Int = 1) {
        self.name = name; self.subtitle = subtitle; self.category = category; self.sub = sub; self.isDrug = drug; self.cost = cost
    }
}

// Perform → Order shows only investigations; drugs/supportive/monitoring/
// procedures live under Perform → Initial Treatment.
let SIM_ORDER_CATEGORIES = ["Labs", "Imaging"]
let SIM_TREATMENT_CATEGORIES = ["Medications", "Supportive care", "Monitoring", "Procedures"]

let SIM_ORDER_CATALOG: [SimOrderItem] = {
    func L(_ n: String, _ s: String, _ sub: String, _ c: Int = 1) -> SimOrderItem { .init(n, s, "Labs", sub, cost: c) }
    func I(_ n: String, _ s: String, _ sub: String, _ c: Int = 1) -> SimOrderItem { .init(n, s, "Imaging", sub, cost: c) }
    func Ab(_ n: String, _ s: String) -> SimOrderItem { .init(n, s, "Medications", "", drug: true) }
    func M(_ n: String, _ s: String) -> SimOrderItem { .init(n, s, "Medications", "", drug: true) }
    func Sc(_ n: String, _ s: String) -> SimOrderItem { .init(n, s, "Supportive care", "") }
    func Mo(_ n: String, _ s: String) -> SimOrderItem { .init(n, s, "Monitoring", "") }
    func Pr(_ n: String, _ s: String) -> SimOrderItem { .init(n, s, "Procedures", "") }
    return [
        // ---- Labs · Hematology ----
        L("CBC", "Complete Blood Count", "Hematology"),
        L("CBC with Differential", "CBC with WBC Differential", "Hematology"),
        L("Peripheral Blood Smear", "Manual Blood Film Review", "Hematology"),
        L("Reticulocyte Count", "Immature RBC Count", "Hematology"),
        L("ESR", "Erythrocyte Sedimentation Rate", "Hematology"),
        L("Haptoglobin", "Hemolysis Marker", "Hematology"),
        L("Direct Coombs", "Direct Antiglobulin Test", "Hematology"),
        L("G6PD Level", "G6PD Enzyme Activity", "Hematology"),
        L("Iron Studies", "Iron / TIBC / Ferritin", "Hematology"),
        L("Vitamin B12", "Cobalamin Level", "Hematology"),
        L("Folate", "RBC Folate", "Hematology"),
        // ---- Labs · Coagulation ----
        L("D-Dimer", "Fibrin Degradation Product", "Coagulation", 2),
        L("Coagulation Panel", "PT / INR / PTT", "Coagulation"),
        L("Fibrinogen", "Clotting Factor Level", "Coagulation"),
        L("Thrombin Time", "Clotting Time", "Coagulation"),
        L("Anti-Xa Level", "Heparin / LMWH Monitoring", "Coagulation"),
        // ---- Labs · Chemistry ----
        L("BMP", "Basic Metabolic Panel", "Chemistry"),
        L("CMP", "Comprehensive Metabolic Panel", "Chemistry"),
        L("U&E", "Urea & Electrolytes", "Chemistry"),
        L("Creatinine", "Renal Function", "Chemistry"),
        L("Hepatic Panel", "Liver Function Tests", "Chemistry"),
        L("GGT", "Gamma-Glutamyl Transferase", "Chemistry"),
        L("CRP", "C-Reactive Protein", "Chemistry"),
        L("Procalcitonin", "Bacterial Sepsis Marker", "Chemistry"),
        L("Lactate", "Serum Lactate", "Chemistry"),
        L("Amylase", "Serum Amylase", "Chemistry"),
        L("Lipase", "Serum Lipase", "Chemistry"),
        L("Magnesium", "Serum Magnesium", "Chemistry"),
        L("Phosphate", "Serum Phosphate", "Chemistry"),
        L("Calcium", "Corrected Calcium", "Chemistry"),
        L("Glucose", "Blood Glucose", "Chemistry"),
        L("HbA1c", "Glycated Haemoglobin", "Chemistry"),
        L("Lipid Panel", "Cholesterol / Triglycerides", "Chemistry"),
        L("Serum Osmolality", "Plasma Osmolality", "Chemistry"),
        L("Fractional Excretion of Sodium (FeNa)", "Prerenal vs intrinsic AKI", "Chemistry"),
        // ---- Labs · Cardiac ----
        L("Troponin", "High-sensitivity Troponin", "Cardiac", 2),
        L("CK-MB", "Cardiac Creatine Kinase", "Cardiac"),
        L("BNP", "NT-proBNP / Natriuretic Peptide", "Cardiac"),
        // ---- Labs · Blood gas ----
        L("ABG", "Arterial Blood Gas", "Blood gas", 2),
        L("VBG", "Venous Blood Gas", "Blood gas"),
        // ---- Labs · Endocrine ----
        L("Thyroid Function", "TSH / T4", "Endocrine"),
        L("Cortisol", "Serum Cortisol", "Endocrine"),
        L("Serum β-hCG", "Pregnancy Test", "Endocrine"),
        // ---- Labs · Tumor markers ----
        L("CA 19-9", "Pancreatic Cancer Marker", "Tumor markers"),
        L("PSA", "Prostate Specific Antigen", "Tumor markers"),
        L("AFP", "Alpha-Fetoprotein", "Tumor markers"),
        L("CEA", "Carcinoembryonic Antigen", "Tumor markers"),
        L("CA-125", "Ovarian Cancer Marker", "Tumor markers"),
        // ---- Labs · Immunology ----
        L("ANA", "Antinuclear Antibodies", "Immunology"),
        L("Anti-dsDNA Antibodies", "SLE disease activity marker", "Immunology"),
        L("Antiphospholipid Panel", "Lupus anticoagulant, aCL, anti-β2-GP1", "Immunology"),
        L("Complement C3/C4", "Complement Levels", "Immunology"),
        L("Rheumatoid Factor", "RF / Anti-CCP", "Immunology"),
        // ---- Labs · Microbiology ----
        L("Blood Cultures", "Identify Bloodstream Infection", "Microbiology", 2),
        L("Blood Cultures x2 Sets", "Two-Site Blood Cultures", "Microbiology", 2),
        L("Urine Culture", "Urine MC&S", "Microbiology"),
        L("Sputum Culture", "Sputum MC&S", "Microbiology"),
        L("Wound Swab", "Wound MC&S", "Microbiology"),
        L("Stool Culture", "Stool MC&S", "Microbiology"),
        L("CSF Analysis", "Lumbar puncture MC&S", "Microbiology", 2),
        L("Yeast/Mold Culture", "Fungal Culture", "Microbiology"),
        // ---- Labs · Molecular ----
        L("Influenza A/B PCR", "Flu RT-PCR", "Molecular"),
        L("RSV PCR", "Respiratory Syncytial Virus", "Molecular"),
        L("Adenovirus PCR", "Adenovirus Detection", "Molecular"),
        L("Enterovirus PCR", "Enterovirus / Rhinovirus", "Molecular"),
        L("HSV PCR", "Herpes Simplex Virus PCR", "Molecular"),
        L("COVID-19 PCR", "SARS-CoV-2 RT-PCR", "Molecular"),
        L("Hepatitis Panel", "Hep A/B/C Serologies", "Molecular"),
        // ---- Labs · Toxicology ----
        L("Urine Drug Screen", "Toxicology Screen", "Toxicology"),
        L("Serum Drug Screen", "Blood Toxicology", "Toxicology"),
        L("Acetaminophen Level", "Paracetamol Level", "Toxicology"),
        L("Salicylate Level", "Aspirin Level", "Toxicology"),
        L("Alcohol Level", "Blood Ethanol", "Toxicology"),
        L("Digoxin Level", "Digoxin Drug Level", "Toxicology"),
        L("Vancomycin Trough", "Vanc Drug Level", "Toxicology"),
        // ---- Labs · Blood bank ----
        L("Type and Crossmatch", "Blood typing & crossmatch", "Blood bank"),
        L("Group and Save", "Blood group & antibody screen", "Blood bank"),
        L("Kleihauer-Betke Test", "Fetomaternal hemorrhage", "Blood bank"),
        // ---- Labs · Urine ----
        L("Urinalysis", "Urine Dipstick", "Urine"),
        L("Urine Microscopy", "Urine MC&S", "Urine"),

        // ---- Imaging ----
        I("Chest X-ray", "PA / AP chest radiograph", "X-ray"),
        I("Abdominal X-ray", "AXR", "X-ray"),
        I("Pelvic X-ray", "Pelvis radiograph", "X-ray"),
        I("Limb X-ray", "Extremity radiograph", "X-ray"),
        I("CT Head", "Non-contrast CT brain", "CT", 2),
        I("CT Chest", "CT thorax", "CT", 2),
        I("CT Abdomen/Pelvis", "CT AP with contrast", "CT", 2),
        I("CT Pulmonary Angiogram", "CTPA for PE", "CT", 2),
        I("CT KUB", "CT for renal stones", "CT", 2),
        I("MRI Brain", "MRI head", "MRI", 2),
        I("MRI Spine", "MRI spinal cord", "MRI", 2),
        I("Abdominal Ultrasound", "US abdomen", "Ultrasound"),
        I("Pelvic Ultrasound", "US pelvis / transvaginal", "Ultrasound"),
        I("Echocardiogram", "Transthoracic echo", "Ultrasound", 2),
        I("Venous Doppler", "Leg Doppler for DVT", "Ultrasound"),
        I("Carotid Doppler", "Carotid duplex", "Ultrasound"),
        I("Barium Swallow", "Contrast swallow (esophagram)", "Fluoroscopy", 2),
        I("Barium Meal", "Upper GI contrast study", "Fluoroscopy", 2),
        I("Barium Enema", "Lower GI contrast study", "Fluoroscopy", 2),
        I("V/Q Scan", "Ventilation-perfusion scan", "Nuclear", 2),
        I("12-lead ECG", "Electrocardiogram", "Cardiac"),

        // ---- Antibiotics (drugs) ----
        Ab("Amoxicillin", "Aminopenicillin"), Ab("Co-amoxiclav", "Amoxicillin-clavulanate"),
        Ab("Flucloxacillin", "Anti-staphylococcal penicillin"), Ab("Benzylpenicillin", "IV penicillin G"),
        Ab("Ceftriaxone", "3rd-gen cephalosporin"), Ab("Cefotaxime", "3rd-gen cephalosporin"),
        Ab("Piperacillin-tazobactam", "Broad-spectrum"), Ab("Meropenem", "Carbapenem"),
        Ab("Vancomycin", "Glycopeptide (MRSA)"), Ab("Gentamicin", "Aminoglycoside"),
        Ab("Azithromycin", "Macrolide"), Ab("Clarithromycin", "Macrolide"),
        Ab("Doxycycline", "Tetracycline"), Ab("Metronidazole", "Anaerobic cover"),
        Ab("Ciprofloxacin", "Fluoroquinolone"), Ab("Clindamycin", "Lincosamide"),

        // ---- Medications (drugs) ----
        M("Aspirin", "Antiplatelet"), M("GTN", "Nitrate"), M("Morphine", "Opioid analgesia"),
        M("Paracetamol", "Analgesic / antipyretic"), M("Ibuprofen", "NSAID"),
        M("Furosemide", "Loop diuretic"), M("Salbutamol", "Beta-2 agonist"),
        M("Hydrocortisone", "Corticosteroid"), M("Adrenaline", "Vasopressor"),
        M("Naloxone", "Opioid antagonist"), M("Ondansetron", "Antiemetic"),
        M("Omeprazole", "Proton-pump inhibitor"), M("Insulin", "Rapid-acting insulin"),
        M("Heparin", "Unfractionated heparin"), M("Enoxaparin", "LMWH"),
        M("Amiodarone", "Antiarrhythmic"), M("Adenosine", "SVT termination"),
        M("Atropine", "Antimuscarinic"), M("Dextrose 50%", "Hypoglycaemia"),
        M("Ringer's Lactate", "IV crystalloid"), M("Normal Saline", "0.9% sodium chloride"),

        // ---- Supportive care ----
        Sc("IV Fluid Bolus", "Crystalloid resuscitation"), Sc("Maintenance Fluids", "Holliday-Segar"),
        Sc("Oxygen Therapy", "Titrate to SpO₂ target"), Sc("Analgesia", "Pain relief"),
        Sc("Antiemetic", "Nausea control"), Sc("NG Tube", "Nasogastric decompression"),
        Sc("Nil By Mouth", "Keep patient NBM"), Sc("Blood Transfusion", "Packed red cells"),
        Sc("Urinary Catheter", "Indwelling catheter"),

        // ---- Monitoring ----
        Mo("Continuous ECG", "Cardiac telemetry"), Mo("Pulse Oximetry", "Continuous SpO₂"),
        Mo("Hourly Observations", "Frequent vital signs"), Mo("Fluid Balance Chart", "Input/output"),
        Mo("Urine Output Monitoring", "Hourly urine output"), Mo("Blood Glucose Monitoring", "Capillary glucose"),
        Mo("Neuro Observations", "GCS & pupils"),

        // ---- Procedures ----
        Pr("IV Cannulation", "Peripheral venous access"), Pr("Arterial Line", "Invasive BP monitoring"),
        Pr("Central Line", "Central venous access"), Pr("Urinary Catheterization", "Bladder catheter"),
        Pr("Lumbar Puncture", "CSF sampling"), Pr("ABG Sampling", "Arterial puncture"),
        Pr("Intubation", "Definitive airway"), Pr("Chest Drain", "Pleural drainage"),
        Pr("DC Cardioversion", "Synchronised shock"), Pr("Wound Dressing", "Wound care"),
    ]
}()

// MARK: - The catalog UI

struct SimOrderView: View {
    @ObservedObject var store: SimulatorStore
    @State private var category = "Labs"
    @State private var sub = "All"
    @State private var query = ""
    @State private var cart: Set<String> = []

    private var subs: [String] {
        var seen: [String] = ["All"]
        for it in SIM_ORDER_CATALOG where it.category == category && !it.sub.isEmpty && !seen.contains(it.sub) { seen.append(it.sub) }
        return seen
    }
    private var items: [SimOrderItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return SIM_ORDER_CATALOG.filter { it in
            guard SIM_ORDER_CATEGORIES.contains(it.category) else { return false }
            if !q.isEmpty { return it.name.lowercased().contains(q) || it.subtitle.lowercased().contains(q) }
            return it.category == category && (sub == "All" || it.sub == sub)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A free-text order for exactly what was typed when it isn't already a catalog
    /// entry — the Investigation Result Engine infers any test, so "barium swallow",
    /// "CT abdomen", etc. can be ordered even though they're not pre-listed.
    private var customItem: SimOrderItem? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 3 else { return nil }
        if SIM_ORDER_CATALOG.contains(where: {
            SIM_ORDER_CATEGORIES.contains($0.category) && $0.name.localizedCaseInsensitiveCompare(q) == .orderedSame
        }) { return nil }
        let l = q.lowercased()
        let imaging = ["x-ray", "xray", "ct", "mri", "ultrasound", "us ", "scan", "angiogram",
                       "radiograph", "doppler", "echo", "swallow", "barium", "fluoroscop", "imaging"]
        let cat = imaging.contains(where: l.contains) ? "Imaging" : "Labs"
        return SimOrderItem(q, "Custom order — the engine will infer the result", cat)
    }

    var body: some View {
        ZStack {
            Sim.background
            VStack(spacing: 10) {
                // Search
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(CX.blue)
                    TextField("", text: $query, prompt: Text("Search or type any order…").foregroundColor(Sim.faint))
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Sim.text).tint(CX.ink).textFieldStyle(.plain)
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Sim.faint) }.buttonStyle(.plain) }
                }
                .padding(13).background(CX.paper, in: Capsule()).overlay(Capsule().stroke(CX.blue, lineWidth: 2))
                .padding(.horizontal, 16).padding(.top, 8)

                // Categories
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(SIM_ORDER_CATEGORIES.enumerated()), id: \.element) { i, c in
                            SimToneChip(text: c, tone: CXTone.at(i + 2), selected: category == c && query.isEmpty) { category = c; sub = "All"; query = "" }
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 2)
                }
                // Sub-filters
                if query.isEmpty && subs.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(subs.enumerated()), id: \.element) { i, s in
                                SimToneChip(text: s, tone: CXTone.at(i + 2), selected: sub == s) { sub = s }
                            }
                        }.padding(.horizontal, 16).padding(.vertical, 2)
                    }
                }

                // List
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if let ci = customItem { row(ci, tone: .ink) }
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, it in row(it, tone: CXTone.at(i)) }
                        Text("\(items.count + (customItem == nil ? 0 : 1)) shown").font(Sim.mono(10)).foregroundStyle(Sim.faint)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }
                    .padding(.horizontal, 16).padding(.top, 4)
                }

                // Send cart
                if !cart.isEmpty {
                    Button {
                        let keys = Array(cart); cart.removeAll()
                        Task { await store.orderMany(keys) }
                    } label: {
                        HStack {
                            if store.busy { ProgressView().tint(CX.onCta) }
                            Image(systemName: "checkmark")
                            Text("Send \(cart.count) to the lab").font(Sim.title(16, .bold))
                        }.foregroundStyle(CX.onCta).frame(maxWidth: .infinity).padding(.vertical, 15)
                        .background(Sim.primary, in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(.plain).disabled(store.busy).padding(.horizontal, 16).padding(.bottom, 8)
                }
            }
        }
        .navigationTitle("Order").navigationBarTitleDisplayMode(.inline).toolbarColorScheme(.light, for: .navigationBar)
    }

    @ViewBuilder private func row(_ it: SimOrderItem, tone: CXTone) -> some View {
        if it.isDrug {
            NavigationLink { SimTreatView(store: store, presetDrug: it.name) } label: { rowBody(it, tone: tone, trailing: .drug) }
                .buttonStyle(.plain)
        } else if let result = store.pictureResult(for: it.key) {
            rowBody(it, tone: tone, trailing: .ordered, picture: result)
        } else {
            let ordered = store.investigationResults[it.key] != nil
            Button {
                if ordered { return }
                if cart.contains(it.key) { cart.remove(it.key) } else { cart.insert(it.key) }
            } label: { rowBody(it, tone: tone, trailing: ordered ? .ordered : (cart.contains(it.key) ? .checked : .unchecked)) }
                .buttonStyle(.plain).disabled(ordered)
        }
    }

    private enum Trailing { case unchecked, checked, ordered, drug }
    /// A colour-outlined order card (tone rotates down the list).
    private func rowBody(_ it: SimOrderItem, tone t: CXTone, trailing: Trailing, picture: SimMonitorRow? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Group {
                    switch trailing {
                    case .unchecked: Image(systemName: "square").foregroundStyle(t.deep)
                    case .checked:   Image(systemName: "checkmark.square.fill").foregroundStyle(t.fill)
                    case .ordered:   Image(systemName: "checkmark.circle.fill").foregroundStyle(Sim.ok)
                    case .drug:      Image(systemName: "pills.fill").foregroundStyle(t.deep)
                    }
                }
                .font(.system(size: 21))
                VStack(alignment: .leading, spacing: 2) {
                    Text(it.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(CX.ink)
                    Text(picture != nil ? "Done. What does it show?" : store.investigationResults[it.key] ?? it.subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(store.investigationResults[it.key] != nil ? CX.ink.opacity(0.8) : t.deep)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if it.isDrug { Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(t.deep) }
                else { Text(String(repeating: "$", count: it.cost)).font(.system(size: 13, weight: .bold)).foregroundStyle(t.deep) }
            }
            if let picture { SimPictureResult(store: store, row: picture) }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .simOutlinedCard(t, corner: 18)
        .contentShape(Rectangle())
    }
}
