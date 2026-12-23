import Foundation

func runCreditAnalyticsTests() {
    suite("Credit analytics") {
        // Made-up figures in the shape the server sends.
        let json = """
        {"days":30,"from":"2026-11-24T10:00:00.123456+00:00","generated_at":"2026-12-24T10:00:00.123456+00:00","first_charge":"2026-12-09T09:00:00.5+00:00",
         "subscribers":{"paying":10,"trial":2,"granted":1},
         "consumed":{"total":624.00,"topup":0,"paying":600,"trial":20,"granted":4,"ended":0},
         "providers":{"gemini":160.00,"elevenlabs":300.00,"openai":164.00,"other":0.00},
         "allocated":{"total":10200.00,"trial":200.00,"grants":12},"topups":{"count":1,"credits":500.00},"adjustments":0,
         "cycle":{"allocated":10000,"used":2500,"heavy":1,"active":2,"moderate":2,"light":1,"inactive":4}}
        """
        guard let a = try? JSONDecoder().decode(CreditAnalytics.self, from: Data(json.utf8)) else { return check(false, "decodes") }
        checkEqual(CreditAnalytics.percentText(a.consumptionRate), "6.1%", "consumed ÷ allocated in the period")
        checkEqual(CreditAnalytics.percentText(a.cycleRate), "25%", "current cycle is its own figure")
        checkEqual(a.providerRows.map(\.provider), [.gemini, .elevenlabs, .openai], "no empty Other row")
        checkEqual(a.providerRows.map { CreditAnalytics.percentText($0.percent) }, ["25.6%", "48.1%", "26.3%"], "provider shares")
        checkEqual(a.providerRows.map { CreditAnalytics.value($0.credits) }, ["$1.60", "$3.00", "$1.64"], "credits ÷ 100")
        checkEqual(a.categoryRows.map(\.count).reduce(0, +), a.subscribers.paying, "every paying subscriber is in one category")
        checkEqual(a.categoryRows.last?.percent, 40, "category share")
        check(a.chargesStartedInPeriod != nil, "says when charges began inside the period")

        let empty = json.replacingOccurrences(of: "\"2026-12-09T09:00:00.5+00:00\"", with: "null")
            .replacingOccurrences(of: "\"total\":10200.00", with: "\"total\":0").replacingOccurrences(of: "\"total\":624.00", with: "\"total\":0")
            .replacingOccurrences(of: "\"other\":0.00", with: "\"other\":8")
        guard let e = try? JSONDecoder().decode(CreditAnalytics.self, from: Data(empty.utf8)) else { return check(false, "decodes with no charges") }
        checkEqual(CreditAnalytics.percentText(e.consumptionRate), "—", "nothing allocated: no rate, not 0% or infinity")
        checkEqual(e.providerRows.count, 4, "Other appears when it has credits")
        checkEqual(e.providerRows[0].percent, 0, "nothing consumed: no division by zero")
        check(e.chargesStartedInPeriod == nil, "no charges, no start date")

        checkEqual([62_400, 999.96, 222.1, 5, 0.02, 0].map(CreditAnalytics.credits), ["62,400", "1,000", "222.1", "5", "<0.1", "0"], "credits")
        checkEqual([62_400, 100, 0.2, 0].map(CreditAnalytics.value), ["$624.00", "$1.00", "<$0.01", "$0.00"], "value")
        checkEqual([0, 0.01, 0.1, 99.96, 130].map(CreditAnalytics.percentText), ["0%", "<0.1%", "0.1%", "100%", "130%"], "percent")
        check(CreditAnalytics.problem(status: 404, body: "{\"code\":\"PGRST202\"}").contains("hasn't been applied"), "missing update is explained")
        check(CreditAnalytics.problem(status: 403, body: "admin_only").contains("admin"), "not an admin")
    }
}
