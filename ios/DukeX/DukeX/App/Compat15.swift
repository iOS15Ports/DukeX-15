import SwiftUI
import UIKit
import PhotosUI

/// iOS 15.2 compatibility shims for the DukeX-15 down-port.
/// On iOS 16+ these forward to the original APIs; on 15.2-15.x they fall back
/// to NavigationView / PHPickerViewController-era behaviour.
struct CompatNavigationStack<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { content() }
        } else {
            NavigationView { content() }
                .navigationViewStyle(.stack)
        }
    }
}

extension View {
    @ViewBuilder
    func compatScrollContentBackground(hidden: Bool) -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(hidden ? .hidden : .visible)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatToolbarBackground(_ visibility: Visibility) -> some View {
        if #available(iOS 16.0, *) {
            self.toolbarBackground(visibility, for: .tabBar)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollDismissesKeyboardInteractively() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }
}

/// PHPickerViewController wrapper (iOS 14+) replacing SwiftUI photosPicker (iOS 16+).
struct CompatPhotoPicker: UIViewControllerRepresentable {
    let onPick: (Data?) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: CompatPhotoPicker
        init(parent: CompatPhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else {
                parent.dismiss()
                parent.onPick(nil)
                return
            }
            provider.loadObject(ofClass: UIImage.self) { [parent] object, _ in
                let data = (object as? UIImage)?.jpegData(compressionQuality: 0.92)
                DispatchQueue.main.async {
                    parent.dismiss()
                    parent.onPick(data)
                }
            }
        }
    }
}

/// Minimal area/line chart replacing Swift Charts (iOS 16+) on iOS 15.2-15.x.
struct CompatActivityChart: View {
    let points: [(date: Date, value: Int)]
    let xDomain: ClosedRange<Date>
    let yUpperBound: Int
    let xAxisLabel: (Date) -> String

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let plot = CGRect(x: 4, y: 8, width: max(size.width - 44, 1), height: max(size.height - 36, 1))
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black.opacity(0.25))
                    .frame(width: plot.width, height: plot.height)
                    .offset(x: plot.minX, y: plot.minY)

                ForEach(0..<5, id: \.self) { index in
                    let fraction = CGFloat(index) / 4
                    let y = plot.minY + plot.height * (1 - fraction)
                    Path { path in
                        path.move(to: CGPoint(x: plot.minX, y: y))
                        path.addLine(to: CGPoint(x: plot.maxX, y: y))
                    }
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 0.5)
                    Text("\(Int((Double(yUpperBound) * Double(fraction)).rounded()))")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .offset(x: plot.maxX + 6, y: y - 7)
                }

                if points.count > 1 {
                    areaPath(in: plot)
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    linePath(in: plot)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                } else if let point = points.first {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .position(position(for: point, in: plot))
                }

                if let first = points.first, let last = points.last, first.date != last.date {
                    Text(xAxisLabel(first.date))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .offset(x: plot.minX, y: plot.maxY + 6)
                    Text(xAxisLabel(last.date))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .offset(x: max(plot.maxX - 44, plot.minX), y: plot.maxY + 6)
                }
            }
        }
    }

    private func position(for point: (date: Date, value: Int), in plot: CGRect) -> CGPoint {
        let span = max(xDomain.upperBound.timeIntervalSince(xDomain.lowerBound), 1)
        let xFraction = point.date.timeIntervalSince(xDomain.lowerBound) / span
        let yFraction = Double(point.value) / Double(max(yUpperBound, 1))
        return CGPoint(
            x: plot.minX + plot.width * CGFloat(min(max(xFraction, 0), 1)),
            y: plot.minY + plot.height * CGFloat(1 - min(max(yFraction, 0), 1))
        )
    }

    private func linePath(in plot: CGRect) -> Path {
        Path { path in
            for (index, point) in points.enumerated() {
                let location = position(for: point, in: plot)
                if index == 0 {
                    path.move(to: location)
                } else {
                    path.addLine(to: location)
                }
            }
        }
    }

    private func areaPath(in plot: CGRect) -> Path {
        Path { path in
            guard let first = points.first, let last = points.last else { return }
            path.move(to: CGPoint(x: position(for: first, in: plot).x, y: plot.maxY))
            for point in points {
                path.addLine(to: position(for: point, in: plot))
            }
            path.addLine(to: CGPoint(x: position(for: last, in: plot).x, y: plot.maxY))
            path.closeSubpath()
        }
    }
}
