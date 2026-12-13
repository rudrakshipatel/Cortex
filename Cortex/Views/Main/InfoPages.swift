import SwiftUI

// MARK: - Shared scaffolding for the Me-page info screens
//
// Privacy Policy, Terms of Use, FAQs and Support are all rendered in-app as
// native scrollable documents (no external website needed). They share one
// header + layout so they stay visually consistent with the rest of Cortex.

/// Contact address used by the Support screen and legal pages.
private let supportEmail = "support@curion.health"

/// A titled, dismissable, scrollable container used by every info page.
private struct InfoPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(CX.title(24)).foregroundStyle(CX.navy)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 26)).foregroundStyle(CX.navySoft)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 10)

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        content
                        Text(CX.versionLabel)
                            .font(CX.label(12)).foregroundStyle(CX.navySoft)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 8)
                    }
                    .padding(.horizontal, 18).padding(.bottom, 28)
                }
            }
        }
    }
}

/// One titled paragraph block inside an info page.
private struct InfoSection: View {
    let heading: String
    let text: String
    var body: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(heading).font(CX.heading(17)).foregroundStyle(CX.navy)
                Text(text).font(CX.body(14)).foregroundStyle(CX.navySoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private func lastUpdatedLine(_ date: String = "June 2026") -> some View {
    Text("Last updated: \(date)")
        .font(CX.label(12)).foregroundStyle(CX.navySoft)
}

// MARK: - Privacy Policy

struct PrivacyPolicyView: View {
    var body: some View {
        InfoPage(title: "Privacy Policy") {
            lastUpdatedLine("13 December 2026")
            InfoSection(heading: "Overview",
                text: "Curion is a clinical-reasoning training game. This policy explains what we collect, why, and the choices you have. We collect as little as possible and never sell your data.")
            InfoSection(heading: "What we collect",
                text: "• Account info: if you sign in with Google or Apple, we receive your name and email to identify your account.\n• Gameplay data: your username, case scores and progress.\n• Device data and app usage: anonymous crash reports, diagnostics and usage analytics to keep the app stable and improve it. To find and fix problems, we may record how you move through the app (screens visited and where you tap). All text and images are hidden in these recordings, so they never show your answers, what you type, your name or any case content. Recordings are kept for up to 30 days.")
            InfoSection(heading: "How we use it",
                text: "To run your account, save your progress, show leaderboards, deliver reminders you opt into, and improve the app. We do not use your data for advertising.")
            InfoSection(heading: "Storage & security",
                text: "Data is stored on Supabase, an encrypted cloud backend. Subscriptions are processed by Apple — we never see your card details. Sign-in is handled by Apple and Google; we never see your password.")
            InfoSection(heading: "Your choices",
                text: "You can edit your display name, turn off notifications in iOS Settings, sign out at any time, or request deletion of your account and data by emailing us.")
            InfoSection(heading: "Medical disclaimer",
                text: "Curion is for education and entertainment only. Nothing in the app is medical advice and it must never be used to diagnose or treat a real patient.")
            InfoSection(heading: "Contact",
                text: "Questions about your privacy? Email \(supportEmail).")
        }
    }
}

// MARK: - Terms of Use

struct TermsOfUseView: View {
    var body: some View {
        InfoPage(title: "Terms of Use") {
            lastUpdatedLine()
            InfoSection(heading: "Acceptance",
                text: "By using Curion you agree to these terms. If you do not agree, please don't use the app.")
            InfoSection(heading: "The service",
                text: "Curion is an educational clinical-reasoning game. Cases, diagnoses and treatments are simplified for training and are not a substitute for professional medical judgment, advice, diagnosis or treatment.")
            InfoSection(heading: "Your account",
                text: "You're responsible for activity on your account and for keeping your sign-in secure. Don't impersonate others or upload offensive content to your profile or username.")
            InfoSection(heading: "Subscriptions",
                text: "Curion Pro is an auto-renewing subscription billed through your Apple ID. It renews unless cancelled at least 24 hours before the period ends. Free trials, if offered, convert to a paid subscription unless cancelled before the trial ends. Manage or cancel anytime in iOS Settings ▸ Apple ID ▸ Subscriptions.")
            InfoSection(heading: "Acceptable use",
                text: "Don't reverse-engineer, abuse, or attempt to disrupt the service, and don't use it for any unlawful purpose.")
            InfoSection(heading: "No warranty",
                text: "Curion is provided \u{201C}as is\u{201D} without warranties of any kind. We are not liable for any clinical decision made in reliance on the app — it is a learning tool, not a medical device.")
            InfoSection(heading: "Changes",
                text: "We may update these terms as the app evolves. Continued use after an update means you accept the revised terms.")
            InfoSection(heading: "Contact",
                text: "Questions about these terms? Email \(supportEmail).")
        }
    }
}

// MARK: - FAQs

struct FAQsView: View {
    private var faqs: [(String, String)] { allFaqs.filter { FeatureFlags.mcqEnabled || !$0.0.contains("MCQ") } }
    private let allFaqs: [(String, String)] = [
        ("What is Curion?",
         "Curion is a game that trains clinical reasoning. You work up patient cases — take a history, examine, order tests, reach a diagnosis, choose treatment — and get a score for every case."),
        ("How is my score calculated?",
         "Every case is scored out of 100. You get the full 100 only for a flawless workup; your score reflects how accurate your history, tests, diagnosis and treatment were. Simulator cases also get a grade from A to F."),
        ("What is the pass mark?",
         "Simulator cases pass at 20 out of 100; practice cases pass at 40. At or above the pass mark the case counts as solved: its score is added to your lifetime score and your case count. Below it the case stays unsolved and nothing is added, so you can try it again."),
        ("What is my average score?",
         "Your lifetime score divided by the number of cases you've solved. It's shown on the Me page as a line chart that updates after every solved case."),
        ("Do MCQs count towards my score?",
         "No — MCQs are free for everyone and are just for practice. Answer one wrong and it comes back after 15–20 more questions; answer it right and it won't appear in the random set again (you can still open it from its topic)."),
        ("What is Curion Pro?",
         "Pro unlocks the full experience, including 1,000 Credits every month. It's an auto-renewing subscription through your Apple ID and may include a free trial. You can cancel anytime in iOS Settings."),
        ("What are Credits?",
         "Credits pay for the AI in Curion: talking with simulator patients, test results and imaging, debriefs and Ask Dr. Vix. Each action uses credits based on what it actually costs to run. Your balance is shown at the top left of the screen."),
        ("How do I get credits?",
         "Pro (monthly or yearly) includes 1,000 free credits every month. A free trial includes 50 credits (monthly plan, 3 days) or 100 credits (yearly plan, 7 days), and you get the full 1,000 as soon as your paid plan starts. Monthly credits refill to 1,000 each month; unused ones don't carry over, except that if 10 or fewer are left they're added to next month. You need more than 10 credits to start a simulator case, but a case you've started is never stopped, even if it uses up the rest. If you run out, you can buy a top-up of 500, 1,000 or 2,000 credits. Top-up credits never expire, and your monthly credits are always used first."),
        ("Does the free simulator case use credits?",
         "No. Everyone's one free simulator case is free, no credits needed."),
        ("How do I report a problem?",
         "Use \u{201C}Facing a Problem? Contact Us\u{201D} on the Me page, or email \(supportEmail).")
    ]

    var body: some View {
        InfoPage(title: "FAQs") {
            ForEach(faqs, id: \.0) { item in
                FAQRow(question: item.0, answer: item.1)
            }
        }
    }
}

private struct FAQRow: View {
    let question: String
    let answer: String
    @State private var open = false

    var body: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        Text(question).font(CX.heading(16)).foregroundStyle(CX.navy)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .font(.system(size: 14, weight: .bold)).foregroundStyle(CX.orange)
                    }
                }.buttonStyle(.plain)
                if open {
                    Text(answer).font(CX.body(14)).foregroundStyle(CX.navySoft)
                        .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Support / Contact Us

struct SupportView: View {
    @Environment(\.openURL) private var openURL

    private var mailURL: URL? {
        let subject = "Curion Support".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return URL(string: "mailto:\(supportEmail)?subject=\(subject)")
    }

    var body: some View {
        InfoPage(title: "Support") {
            CXCard {
                VStack(spacing: 12) {
                    Image(systemName: "envelope.fill")
                        .font(.system(size: 40)).foregroundStyle(CX.orange)
                    Text("Facing a problem?")
                        .font(CX.heading(18)).foregroundStyle(CX.navy)
                    Text("We'd love to help. Email us and we'll get back to you as soon as we can — usually within a couple of days.")
                        .font(CX.body(14)).foregroundStyle(CX.navySoft)
                        .multilineTextAlignment(.center).lineSpacing(3)
                    Button {
                        if let url = mailURL { openURL(url) }
                    } label: {
                        Text("Email Support").font(CX.heading(17)).foregroundStyle(CX.onCta)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
                    .padding(.top, 4)
                    Text(supportEmail).font(CX.label(13)).foregroundStyle(CX.teal)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }

            InfoSection(heading: "Before you write",
                text: "Many quick questions are answered in the FAQs on the Me page — give those a look first, they might save you a wait.")
            InfoSection(heading: "Helpful details to include",
                text: "• What you were doing when the problem happened\n• Your username\n• Your device and iOS version\n• A screenshot if you have one")
        }
    }
}
