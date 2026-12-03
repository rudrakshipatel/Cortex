import SwiftUI

// =============================================================================
// Simulator — comprehensive diagnosis list + searchable picker for the Discharge
// "What's your diagnosis?" step. The dropdown offers differentials across every
// system (not just the current case's options); the chosen diagnosis is checked
// against the case's truth in the debrief.
// =============================================================================

let SIM_DIAGNOSES: [String] = [
    // Cardiovascular
    "Acute coronary syndrome (ACS)", "ST-elevation myocardial infarction (STEMI)",
    "Non-ST-elevation myocardial infarction (NSTEMI)", "Unstable angina", "Stable angina",
    "Acute heart failure", "Cardiogenic shock", "Atrial fibrillation", "Supraventricular tachycardia",
    "Ventricular tachycardia", "Complete heart block", "Aortic dissection", "Ruptured abdominal aortic aneurysm",
    "Pericarditis", "Myocarditis", "Cardiac tamponade", "Infective endocarditis", "Aortic stenosis",
    "Hypertensive emergency", "Deep vein thrombosis (DVT)", "Pulmonary embolism (PE)",
    // Respiratory
    "Community-acquired pneumonia", "Hospital-acquired pneumonia", "Aspiration pneumonia",
    "COPD exacerbation", "Asthma exacerbation", "Pneumothorax", "Tension pneumothorax",
    "Pleural effusion", "Bronchiectasis", "Lung cancer", "Pulmonary oedema", "ARDS",
    "Bronchiolitis", "Croup", "Epiglottitis", "Pulmonary tuberculosis",
    // Gastrointestinal
    "Acute appendicitis", "Acute cholecystitis", "Ascending cholangitis", "Acute pancreatitis",
    "Peptic ulcer disease", "Upper GI bleed", "Lower GI bleed", "Small bowel obstruction",
    "Large bowel obstruction", "Diverticulitis", "Mesenteric ischaemia", "Perforated viscus",
    "Gastroenteritis", "Crohn's disease flare", "Ulcerative colitis flare", "Ischaemic colitis",
    "Acute hepatitis", "Decompensated liver cirrhosis", "GORD", "Bowel perforation",
    // Neurological
    "Ischaemic stroke", "Haemorrhagic stroke", "Transient ischaemic attack (TIA)",
    "Subarachnoid haemorrhage", "Subdural haematoma", "Extradural haematoma", "Bacterial meningitis",
    "Viral encephalitis", "Seizure", "Status epilepticus", "Migraine", "Guillain-Barré syndrome",
    "Bell's palsy", "Brain tumour", "Spinal cord compression", "Delirium",
    // Renal / Urology
    "Acute kidney injury (AKI)", "Chronic kidney disease", "Urinary tract infection", "Pyelonephritis",
    "Renal colic / ureteric stone", "Acute urinary retention", "Nephrotic syndrome", "Nephritic syndrome",
    "Rhabdomyolysis", "Testicular torsion",
    // Endocrine / Metabolic
    "Diabetic ketoacidosis (DKA)", "Hyperosmolar hyperglycaemic state (HHS)", "Hypoglycaemia",
    "Thyroid storm", "Myxoedema coma", "Addisonian crisis", "Hyperthyroidism", "Hypothyroidism",
    "Hyponatraemia", "Hyperkalaemia", "Hypercalcaemia",
    // Infection / Sepsis
    "Sepsis", "Septic shock", "Cellulitis", "Necrotising fasciitis", "Osteomyelitis", "Septic arthritis",
    "Neutropenic sepsis", "Malaria", "Influenza", "COVID-19", "Dengue fever",
    // Haematology
    "Iron deficiency anaemia", "Vitamin B12 deficiency", "Haemolytic anaemia", "Sickle cell crisis",
    "Disseminated intravascular coagulation (DIC)", "Immune thrombocytopenia", "Acute leukaemia", "Lymphoma",
    // Rheumatology
    "Gout", "Rheumatoid arthritis", "SLE flare", "Giant cell arteritis", "Polymyalgia rheumatica",
    // Surgery / Trauma
    "Long bone fracture", "Traumatic head injury", "Compartment syndrome", "Major trauma",
    // Obstetrics / Gynaecology
    "Ectopic pregnancy", "Miscarriage", "Pre-eclampsia", "Eclampsia", "Pelvic inflammatory disease",
    "Ovarian torsion", "Placental abruption",
    // Paediatrics
    "Febrile convulsion", "Intussusception", "Pyloric stenosis", "Kawasaki disease",
    "Meningococcal septicaemia", "Paediatric dehydration",
    // Toxicology / Psychiatry
    "Paracetamol overdose", "Opioid overdose", "Tricyclic antidepressant overdose", "Salicylate overdose",
    "Carbon monoxide poisoning", "Alcohol intoxication", "Alcohol withdrawal", "Deliberate self-harm",
    // Allergy / General
    "Anaphylaxis", "Angioedema", "Stevens-Johnson syndrome", "Vasovagal syncope", "Dehydration",
]

/// A searchable "What's your diagnosis?" field with an expanding suggestion list.
struct SimDiagnosisPicker: View {
    @Binding var selected: String
    var onSelect: (String) -> Void
    @State private var text = ""
    @State private var open = false

    private var matches: [String] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return SIM_DIAGNOSES }
        return SIM_DIAGNOSES.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("", text: $text, prompt: Text("e.g. Community-acquired pneumonia").foregroundColor(Sim.faint))
                    .font(Sim.title(15)).foregroundStyle(Sim.text).tint(Sim.accent).textFieldStyle(.plain)
                    .onChange(of: text) { _, _ in open = true }
                Button { open.toggle() } label: {
                    Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(Sim.faint)
                }.buttonStyle(.plain)
            }
            .padding(14)
            .background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected.isEmpty ? Sim.hair : Sim.accent, lineWidth: 1.5))

            if open {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        // Custom free-text diagnosis — use whatever was typed when it
                        // isn't an exact match in the list (e.g. a spelling the list
                        // doesn't carry). Lets the player commit ANY diagnosis.
                        let custom = text.trimmingCharacters(in: .whitespaces)
                        if !custom.isEmpty, !SIM_DIAGNOSES.contains(where: { $0.caseInsensitiveCompare(custom) == .orderedSame }) {
                            Button {
                                selected = custom; text = custom; open = false; onSelect(custom)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "plus.circle.fill").foregroundStyle(Sim.accent)
                                    Text("Use “\(custom)”").font(Sim.title(14)).foregroundStyle(Sim.text)
                                        .lineLimit(1)
                                    Spacer()
                                    if selected == custom { Image(systemName: "checkmark").foregroundStyle(Sim.accent) }
                                }.padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider().overlay(Sim.hair)
                        }
                        ForEach(matches, id: \.self) { dx in
                            Button {
                                selected = dx; text = dx; open = false; onSelect(dx)
                            } label: {
                                HStack {
                                    Text(dx).font(Sim.title(14)).foregroundStyle(Sim.text)
                                    Spacer()
                                    if selected == dx { Image(systemName: "checkmark").foregroundStyle(Sim.accent) }
                                }.padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider().overlay(Sim.hair)
                        }
                    }
                }
                .frame(maxHeight: 280)
                .background(Sim.card, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Sim.hair, lineWidth: 1.5))
            }
        }
        .onAppear { if !selected.isEmpty { text = selected } }
    }
}
