import SwiftUI
import UIKit

struct CameraView: View {
    @StateObject private var cam = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showPhoto = false
    @State private var focusPoint: CGPoint?
    @State private var adjusting: Adjust?

    enum Adjust { case exposure, warmth }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if cam.authorized {
                VStack(spacing: 14) {
                    topBar
                    viewfinder
                    bottomBar
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            } else {
                noAccess
            }
            if let text = cam.message {
                Text(text)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(Color(white: 0.15)))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 150)
                    .onTapGesture { cam.message = nil }
                    .task(id: text) {
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        if cam.message == text { cam.message = nil }
                    }
            }
        }
        .statusBarHidden(true)
        .onAppear { cam.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { cam.start() } else if phase == .background { cam.stop() }
        }
        .onChange(of: cam.shots) { _, _ in showPhoto = true }
        .fullScreenCover(isPresented: $showPhoto) {
            PhotoView(image: cam.lastPhoto)
        }
    }

    // MARK: - top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            Text("ЗЕРНО")
                .font(.system(size: 15, weight: .bold))
                .tracking(2)
            Spacer()
            Button(action: cam.cycleFlash) {
                Image(systemName: flashIcon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(cam.flash == .off ? Color.gray : Color.orange)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Вспышка")
            if cam.hasUltraWide && !cam.isFront {
                Button(action: cam.toggleLens) {
                    Text(cam.ultraWide ? "0,5×" : "1×")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Объектив")
            }
            Picker("Режим", selection: $cam.mode) {
                Text("Цвет").tag(FilmMode.color)
                Text("Ч/Б").tag(FilmMode.bw)
            }
            .pickerStyle(.segmented)
            .frame(width: 128)
        }
        .foregroundStyle(.white)
    }

    private var flashIcon: String {
        switch cam.flash {
        case .on: return "bolt.fill"
        case .auto: return "bolt.badge.automatic.fill"
        case .off: return "bolt.slash.fill"
        }
    }

    // MARK: - viewfinder

    private var viewfinder: some View {
        GeometryReader { geo in
            ZStack {
                if let image = cam.preview {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    Color(white: 0.05)
                }
                if let p = focusPoint {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.orange, lineWidth: 1.5)
                        .frame(width: 72, height: 72)
                        .position(p)
                }
                if cam.busy {
                    ProgressView().tint(.white).scaleEffect(1.3)
                }
                VStack(spacing: 8) {
                    Spacer()
                    if let a = adjusting { slider(for: a) }
                    HStack(spacing: 8) {
                        chip(icon: "thermometer.medium", text: signed(cam.warmth), active: adjusting == .warmth) {
                            adjusting = adjusting == .warmth ? nil : .warmth
                        }
                        chip(icon: "sun.max", text: signed(cam.ev), active: adjusting == .exposure) {
                            adjusting = adjusting == .exposure ? nil : .exposure
                        }
                        Spacer()
                    }
                }
                .padding(10)
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                guard geo.size.width > 0, geo.size.height > 0 else { return }
                cam.focus(at: CGPoint(x: location.x / geo.size.width, y: location.y / geo.size.height))
                focusPoint = location
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                    if focusPoint == location { focusPoint = nil }
                }
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .frame(maxHeight: .infinity)
    }

    private func chip(icon: String, text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(text).monospacedDigit()
            }
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(height: 38)
            .foregroundStyle(active ? Color.black : Color.white)
            .background(Capsule().fill(active ? Color.white : Color.black.opacity(0.55)))
        }
    }

    @ViewBuilder
    private func slider(for a: Adjust) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(a == .exposure ? "Экспозиция" : "Баланс белого: холоднее ← → теплее")
                Spacer()
                Text(signed(a == .exposure ? cam.ev : cam.warmth)).bold().monospacedDigit()
            }
            .font(.system(size: 13))
            if a == .exposure {
                Slider(value: $cam.ev, in: -2...2, step: 0.5)
            } else {
                Slider(value: $cam.warmth, in: -3...3, step: 1)
            }
        }
        .tint(.orange)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.6)))
    }

    private func signed(_ v: Double) -> String {
        let s = v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
        return v > 0 ? "+" + s : s
    }

    // MARK: - bottom bar

    private var bottomBar: some View {
        HStack {
            Button {
                if cam.lastPhoto != nil { showPhoto = true }
            } label: {
                Group {
                    if let photo = cam.lastPhoto {
                        Image(uiImage: photo).resizable().scaledToFill()
                    } else {
                        Color(white: 0.1)
                    }
                }
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.4), lineWidth: 1))
            }
            .accessibilityLabel("Последний снимок")
            Spacer()
            Button(action: cam.capture) {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 80, height: 80)
                    Circle().fill(Color.white).frame(width: 66, height: 66)
                }
            }
            .disabled(cam.busy)
            .accessibilityLabel("Снять")
            Spacer()
            Button(action: cam.flip) {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 22))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(Color(white: 0.12)))
            }
            .accessibilityLabel("Сменить камеру")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - no camera access

    private var noAccess: some View {
        VStack(spacing: 16) {
            Text("ЗЕРНО").font(.system(size: 28, weight: .bold)).tracking(3)
            Text("Разрешите «Зерну» доступ к камере в Настройках.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Открыть Настройки") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .padding(32)
    }
}

/// The finished photo, full screen.
struct PhotoView: View {
    let image: UIImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.18)))
            }
            .padding(16)
            .accessibilityLabel("Закрыть")
        }
        .overlay(alignment: .bottom) {
            Text("Снимок уже в «Фото»")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.bottom, 24)
        }
        .statusBarHidden(true)
    }
}
