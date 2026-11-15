// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Charts
import SwiftUI

/// Live line chart of numeric lines (Arduino Serial Plotter format), one series per column or label.
/// Pause and Clear live in the display bar above and act on the plot as well.
struct PlotterView: View {
    let session: Session

    private var xDomain: ClosedRange<Int> {
        let xs = session.plotSeries.flatMap { [$0.points.first?.x, $0.points.last?.x] }.compactMap { $0 }
        guard let low = xs.min(), let high = xs.max(), low < high else { return 0...1 }
        return low...high
    }

    var body: some View {
        if session.plotSeries.isEmpty {
            ContentUnavailableView {
                Label("No Plot Data", systemImage: "chart.xyaxis.line")
            } description: {
                Text("Send lines of numbers separated by commas, spaces or tabs, optionally as label:value.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Chart {
                ForEach(session.plotSeries) { series in
                    ForEach(series.points) { point in
                        LineMark(x: .value("Sample", point.x), y: .value("Value", point.y),
                                 series: .value("Series", series.name))
                            .foregroundStyle(by: .value("Series", series.name))
                    }
                }
            }
            .chartYScale(domain: Session.plotDomain(session.plotSeries))
            .chartXScale(domain: xDomain)   // fit the sliding window instead of always starting at sample 0
            .chartLegend(position: .bottom)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                Button { Panels.exportPlot(session) } label: { Label("Export Plot as CSV…", systemImage: "square.and.arrow.up") }
                    .labelStyle(.iconOnly)
                    .help("Export Plot as CSV…")
                    .accessibilityLabel("Export Plot as CSV…")
                    .padding(8)
            }
        }
    }
}
