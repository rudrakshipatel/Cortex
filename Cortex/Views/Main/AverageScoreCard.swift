import SwiftUI
import Charts

/// Me tab: "Average Score" (lifetime score ÷ cases) with a red line chart of the
/// lifetime score (y) against the number of cases solved (x).
struct AverageScoreCard: View {
    @EnvironmentObject var app: AppState

    /// Chart points, starting from the origin (0 cases, 0 score) so even the
    /// first solved case draws a line. AppState keeps the history in step with
    /// the lifetime score and the case count.
    private var points: [ScorePoint] {
        app.scoreHistory.isEmpty ? [] : [ScorePoint(cases: 0, score: 0)] + app.scoreHistory
    }

    /// Y-axis top: a round number a little above the current lifetime score.
    private var yMax: Int {
        let top = max(100, Int(Double(points.map(\.score).max() ?? 0) * 1.15))
        let step = top <= 200 ? 25 : (top <= 1000 ? 100 : 500)
        return (top + step - 1) / step * step
    }
    private var xMax: Int { max(1, points.last?.cases ?? 1) }

    var body: some View {
        card
            // Seeds the first point for players who had cases before the chart
            // existed; after that AppState keeps the history in step by itself.
            .onAppear { app.syncAverageHistory() }
            .animation(.easeInOut(duration: 0.35), value: app.scoreHistory)
    }

    private var card: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Average Score").font(CX.title(22)).foregroundStyle(CX.ink)
                    Spacer()
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(Self.format(app.averageScore)).font(CX.title(26)).foregroundStyle(CX.red)
                        Text("/ 100").font(CX.label(12)).foregroundStyle(CX.muted)
                    }
                }
                Text("LIFETIME SCORE ÷ CASES").cxKicker(CX.muted, size: 10)

                if points.isEmpty {
                    Text("Solve a case to see your score grow here.")
                        .font(CX.body(14)).foregroundStyle(CX.muted)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Text("Lifetime score").font(CX.label(11)).foregroundStyle(CX.muted)
                    Chart {
                        ForEach(points, id: \.cases) { p in
                            LineMark(x: .value("Cases solved", p.cases), y: .value("Lifetime score", p.score))
                                .foregroundStyle(CX.red)
                                .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            PointMark(x: .value("Cases solved", p.cases), y: .value("Lifetime score", p.score))
                                .foregroundStyle(CX.red)
                                .symbolSize(p.cases == xMax ? 70 : 28)
                        }
                    }
                    .chartYScale(domain: 0...yMax, range: .plotDimension(startPadding: 4, endPadding: 6))
                    .chartXScale(domain: 0...xMax, range: .plotDimension(startPadding: 6, endPadding: 16))
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { _ in
                            AxisGridLine().foregroundStyle(CX.hairline)
                            AxisValueLabel().foregroundStyle(CX.muted)
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: xMax <= 8 ? Array(0...xMax) : Array(stride(from: 0, through: xMax, by: max(1, xMax / 5)))) { _ in
                            AxisGridLine().foregroundStyle(CX.hairline.opacity(0.5))
                            AxisValueLabel(anchor: .top).foregroundStyle(CX.muted)
                        }
                    }
                    .frame(height: 180)
                    Text("Cases solved").font(CX.label(11)).foregroundStyle(CX.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }

    private static func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }
}
