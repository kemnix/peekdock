import SwiftUI

enum EyeState: Equatable {
    case idle       // Zoom未起動 — キョロキョロ
    case focused    // Zoom起動中 — 収束停止
    case active     // キャプチャ中 — 細目でじっと見る
}

struct EyeAnimationView: View {
    let state: EyeState

    @State private var pupilOffset: CGSize = .zero

    private let eyeWidth: CGFloat = 16
    private let pupilSize: CGFloat = 7

    private var eyeHeight: CGFloat {
        state == .active ? 9 : 16
    }

    var body: some View {
        HStack(spacing: 6) {
            singleEye
            singleEye
        }
        // Restarted whenever `state` changes and cancelled when the view goes away
        // (e.g. when the notch panel is closed), so no loop outlives the view.
        .task(id: state) { await animationLoop(for: state) }
    }

    private var singleEye: some View {
        ZStack {
            Ellipse()
                .fill(.white)
                .frame(width: eyeWidth, height: eyeHeight)

            Circle()
                .fill(.black)
                .frame(width: pupilSize, height: min(pupilSize, eyeHeight - 2))
                .offset(pupilOffset)
        }
        .animation(.easeInOut(duration: 0.3), value: eyeHeight)
        .animation(.easeInOut(duration: 0.5), value: pupilOffset)
    }

    private func animationLoop(for state: EyeState) async {
        let (range, interval): (CGSize, Duration) = switch state {
        case .idle: (CGSize(width: 5, height: 5), .milliseconds(600))     // キョロキョロ
        case .focused: (CGSize(width: 3, height: 2), .seconds(1))
        case .active: (CGSize(width: 2, height: 1), .seconds(2))
        }
        while !Task.isCancelled {
            pupilOffset = CGSize(
                width: CGFloat.random(in: -range.width...range.width),
                height: CGFloat.random(in: -range.height...range.height)
            )
            try? await Task.sleep(for: interval)
        }
    }
}
