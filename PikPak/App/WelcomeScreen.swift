import SwiftUI

struct WelcomeScreen: View {
    var login: (() -> Void)? = nil
    let explore: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 640 && proxy.size.height < 580
            ScrollView {
                if wide {
                    HStack(spacing: 28) {
                        artwork.frame(width: 300)
                        VStack(spacing: 32) {
                            identity
                            actions
                        }
                        .frame(maxWidth: 370)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                } else {
                    VStack(spacing: 24) {
                        Spacer(minLength: 12)
                        if proxy.size.height >= 480 {
                            artwork
                        }
                        identity
                        Spacer(minLength: 20)
                        actions.padding(.bottom, 24)
                    }
                    .padding(.horizontal, 30)
                    .frame(maxWidth: 480, minHeight: proxy.size.height)
                    .frame(maxWidth: .infinity)
                }
            }
            #if os(iOS)
            .scrollBounceBehavior(.basedOnSize)
            #endif
        }
    }

    private var identity: some View {
        VStack(spacing: 8) {
            #if os(iOS)
            Text("PikPak").font(.system(.largeTitle, design: .rounded, weight: .bold))
            #else
            Text("PikPak").font(.system(size: 42, weight: .bold, design: .rounded))
            #endif
            Text("云盘与影视库").font(.title3).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }

    private var artwork: some View {
        ZStack {
            cover(2).rotationEffect(.degrees(-13)).offset(x: -75, y: 9)
            cover(3).rotationEffect(.degrees(13)).offset(x: 75, y: 9)
            cover(0)
            #if os(iOS)
            Image(systemName: "play.circle.fill")
                .font(.system(size: 58, weight: .regular))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
            #endif
        }
        .frame(height: 212)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var actions: some View {
        VStack(spacing: 16) {
            if let login {
                Button(action: login) {
                    Text("登录 PikPak").frame(maxWidth: .infinity)
                }.primaryActionStyle().controlSize(.large)
                Button("体验示例空间", action: explore)
            } else {
                Button(action: explore) {
                    Text("体验示例空间").frame(maxWidth: .infinity)
                }
                .primaryActionStyle()
                .controlSize(.large)
                .accessibilityIdentifier("explore")
                Text("云端预览使用本地示例，不会访问你的账号。")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private func cover(_ number: Int) -> some View {
        Landscape(scene: number, width: 126, height: 178).frame(width: 126, height: 178)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 13, y: 9)
    }
}
