import SwiftUI

// MARK: - Shared scaffolding for the Me-page info screens
//
// Privacy Policy, Terms of Use, FAQs and Support are all rendered in-app as
// native scrollable documents. The privacy policy and terms use the same words as
// the website (cortex-site `_src/legal_text.py`): change them there first. They share one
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

private func lastUpdatedLine(_ date: String) -> some View {
    Text("Last updated: \(date)")
        .font(CX.label(12)).foregroundStyle(CX.navySoft)
}

// MARK: - Privacy Policy

struct PrivacyPolicyView: View {
    var body: some View {
        InfoPage(title: "Privacy Policy") {
            lastUpdatedLine("26 December 2026")
            InfoSection(heading: "Overview",
                text: "Curion is a clinical-reasoning training app. This policy explains what we collect, why, who helps us process it, and the choices you have. We never sell your data and we don't show ads in the app.")
            InfoSection(heading: "What we collect",
                text: "• Account: when you sign in with Apple, Google or email, we receive your email address and, if it is shared with us, your name.\n• Profile and progress: your username, country, stage of training, exam and goals, your scores, progress and learning insights, and your Credits balance and history. Some features show your username and score to other players.\n• What you say, type and do in cases: your questions, orders, diagnoses and plans, the replies, and your scores and debriefs. We keep these as text so you can resume a case and see your feedback. We don't keep recordings of your voice.\n• Cases you make: the topic, description and settings you enter, any PDF you upload, and the case made from them.\n• Purchases: what you bought and your subscription status. We never see your card details.\n• App usage and device data: the screens and features you use, crash reports, your device model, system and app version, and time zone. When you're signed in this is linked to your account, so we can find and fix your problem.\n• Notifications: if you allow them, a token that lets us send notifications to your device.\n• How you found Curion: see “Ads and creator links” below.")
            InfoSection(heading: "How we use it",
                text: "To run your account, save your progress, run and score cases, provide the AI features, handle subscriptions and Credits, send reminders you allow, answer you when you write to us, prevent abuse, and improve the app.")
            InfoSection(heading: "AI features and your voice",
                text: "AI plays the patients, examiners and Dr. Vix, scores your cases, writes debriefs and learning plans, and makes new cases and images. To do this, what you say, type or upload in those features is sent to the AI providers listed below.\n\nThe microphone is used only in a case, only while it is switched on, and only with your permission. Your speech is sent to a speech service to be turned into text. We keep the text, not the audio.\n\nPlease don't enter or upload information that could identify a real patient or another person.")
            InfoSection(heading: "PDFs you upload",
                text: "A PDF you upload in Make Your Own Cases is used only to make your case. Our copy is deleted once the case has been made or has failed. The AI provider's copy is deleted then too, or within 48 hours at the latest. The finished case stays in your account until you delete it.")
            InfoSection(heading: "Ads and creator links",
                text: "We advertise Curion in other places and work with creators who share links to it. We measure which ads and links bring people here. We don't sell your data or use your case content for advertising.\n\n• Ads: we may use AppsFlyer to learn which ad led to an install and whether it led to a sign-up or purchase. It receives technical data such as your IP address, device type and app events, an account number and, only if you allow tracking when asked, your device's advertising ID. In the European Economic Area, the UK and Switzerland we don't use this measurement unless you allow tracking.\n• Creator links: we use GoMarketMe to know when someone came through a creator's link. The link page and a newly installed app send it technical details, such as device type, screen size and time zone, to match the two. If you came through a link, your purchases are reported to it so the creator can be paid. Creators don't get your name or email from us.\n\nYou can change your mind any time in Settings ▸ Privacy & Security ▸ Tracking.")
            InfoSection(heading: "Who processes your data for us",
                text: "We share only what each service needs to do its job:\n\n• Supabase and Cloudflare: our database, sign-in, servers and file storage.\n• Google (Gemini) and OpenAI: AI conversations, scoring, case writing and images.\n• ElevenLabs and Deepgram: turning speech into text and giving patients a voice.\n• PostHog: app usage and crash reports. It receives your account number, email, name and profile details such as country.\n• RevenueCat: subscriptions and purchases. It receives your account number, email and name.\n• Apple and Google: sign-in; Apple also handles payments and notifications.\n• AppsFlyer and GoMarketMe: measuring ads and creator links, as described above.\n\nThese companies handle data under their own terms and may process it in other countries, including the United States. We may also share information if the law requires it.")
            InfoSection(heading: "Storage and how long we keep it",
                text: "Your data is sent over encrypted connections and stored on Supabase. We keep your account, progress and case history while you have an account. Apple handles payments and we never see your card details.")
            InfoSection(heading: "Deleting your account",
                text: "You can delete your account in the app: Me ▸ Delete account. This permanently deletes your sign-in, profile, progress, case conversations and scores, the cases you made and your Credits.\n\nSome records can remain: purchase records, technical logs, and usage or measurement data already held by the services above. To ask us to erase these too, email \(supportEmail) from the address linked to your account. We may have to keep some purchase records by law.\n\nDeleting your account doesn't cancel a subscription. Cancel it in Settings ▸ your name ▸ Subscriptions.")
            InfoSection(heading: "Your choices and rights",
                text: "You can change your username, turn off notifications or the microphone in your device settings, and sign out at any time. Depending on where you live, you may also have the right to see, correct, export or erase your data, to object to how we use it, or to complain to your data protection authority. Email \(supportEmail) and we'll help.")
            InfoSection(heading: "Children",
                text: "Curion is for students and professionals training in medicine who are 18 or older. It isn't directed at anyone under 18 and we don't knowingly collect their data. If you think someone under 18 has given us data, email us and we'll delete it.")
            InfoSection(heading: "Medical disclaimer",
                text: "Curion is for education only. Nothing in the app is medical advice and it must never be used to diagnose or treat a real patient.")
            InfoSection(heading: "Changes",
                text: "We may update this policy as the app changes. We'll change the date at the top when we do.")
            InfoSection(heading: "Contact",
                text: "Questions about your privacy? Email \(supportEmail).")
        }
    }
}

// MARK: - Terms of Use

struct TermsOfUseView: View {
    var body: some View {
        InfoPage(title: "Terms of Use") {
            lastUpdatedLine("26 December 2026")
            InfoSection(heading: "Acceptance",
                text: "By using Curion you agree to these terms. You must be 18 or older to use Curion. If you do not agree, please don't use the app.")
            InfoSection(heading: "The service",
                text: "Curion is an educational clinical-reasoning app. Cases, diagnoses and treatments are simplified for training and are not a substitute for professional medical judgment, advice, diagnosis or treatment. Never use Curion to make decisions about a real patient.")
            InfoSection(heading: "AI content",
                text: "AI plays the patients, examiners and mentor, and makes scores, feedback, learning plans, images, videos and some cases. AI can be wrong, incomplete or out of date. Check anything important against current guidelines and your teachers. Patients in Curion are fictional and their voices, pictures and scans are for training only.")
            InfoSection(heading: "Exam practice",
                text: "Curion is an independent practice tool. It is not affiliated with or endorsed by the Australian Medical Council or any other exam body, and exam names belong to their owners. Practice scores and marks are estimates for learning. They don't predict or guarantee an exam result.")
            InfoSection(heading: "Your account",
                text: "You're responsible for activity on your account and for keeping your sign-in secure. Don't share your account, impersonate others or use an offensive username. You can delete your account in the app: Me ▸ Delete account.")
            InfoSection(heading: "Cases you make and files you upload",
                text: "Your text and files stay yours. You give us permission to process them, with our service providers, to make and run your case.\n\n• Only upload material you have the right to use.\n• Never upload or enter information that could identify a real patient or another person.\n• Don't make cases that are unlawful, hateful or sexual, or that aren't for medical learning.\n\nA case made by AI isn't checked by a doctor before you play it. We may remove content that breaks these terms.")
            InfoSection(heading: "Subscriptions",
                text: "Curion Pro is an auto-renewing subscription billed through your Apple ID. It renews unless cancelled at least 24 hours before the period ends. Free trials, if offered, convert to a paid subscription unless cancelled before the trial ends. A discount code applies only for the period shown when you buy. Manage or cancel any time in Settings ▸ your name ▸ Subscriptions.")
            InfoSection(heading: "Credits",
                text: "AI features (such as AI simulator cases, Make Your Own Cases and Ask Dr. Vix) use Credits. The amount depends on what each action costs to run, so it varies from case to case.\n\nPro includes a monthly allowance of Credits that refills each month; a free trial includes fewer. Unused monthly Credits don't carry over, except that if 10 or fewer are left they are added to the next month. Top-up Credits are one-time purchases for Pro members; they don't expire and are used after your monthly Credits.\n\nCredits have no cash value, can't be transferred and can only be used in Curion. When you run out, AI features pause until your Credits refill or you top up. If you delete your account, unused Credits are lost. Refunds for purchases are handled by Apple under their policies.")
            InfoSection(heading: "Creators and partners",
                text: "Some creators earn a commission when people who come through their link subscribe. You don't pay more because of it.")
            InfoSection(heading: "Our content",
                text: "The cases, videos, characters, pictures and design in Curion belong to us or our licensors. You may use them for your own learning. Don't copy, sell, publish or use them to train AI systems without our permission.")
            InfoSection(heading: "Acceptable use",
                text: "Don't reverse-engineer, abuse, overload or attempt to disrupt the service, get around its limits, or use it for any unlawful purpose. We may limit or close accounts that do.")
            InfoSection(heading: "No warranty",
                text: "Curion is provided “as is” without warranties of any kind, and features may change or be unavailable at times. As far as the law allows, we are not liable for any clinical decision made in reliance on the app; it is a learning tool, not a medical device. Nothing in these terms limits rights you have by law.")
            InfoSection(heading: "Governing law",
                text: "These terms are governed by the laws of India. You also keep any consumer rights you have under the law where you live.")
            InfoSection(heading: "Changes",
                text: "We may update these terms as the app changes. Continued use after an update means you accept the revised terms.")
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
         "Curion is an app that trains clinical reasoning. You work up patient cases — take a history, examine, order tests, reach a diagnosis, choose treatment — and get a score for every case."),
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
        ("How do I delete my account?",
         "Open Me ▸ Delete account. This permanently deletes your account and all your progress. It doesn't cancel a subscription, so cancel that first in Settings ▸ your name ▸ Subscriptions."),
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
