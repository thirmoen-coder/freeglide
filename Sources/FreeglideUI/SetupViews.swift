import Combine
import SwiftUI
import FreeglideCore
import FreeglideSpeech

/// One permission with its own reason, state and button. Used in the welcome window and in settings.
struct PermissionRow: View {
    let permission: Permission
    @ObservedObject var setup: SetupModel
    let openSystemSettings: (Permission) -> Void
    private var state: PermissionState? { setup.permissions[permission] }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 26, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: AppStrings.permission(permission)).font(.system(size: 14, weight: .semibold))
                    Label(AppStrings.permissionState(state),
                          systemImage: state == .granted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(state == .granted ? Theme.accent : Theme.muted)
                }
                .accessibilityElement(children: .combine)
                Text(verbatim: AppStrings.reason(permission))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if state == .denied {
                    Text(verbatim: AppStrings.deniedHint).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if state == .denied {
                    Button(AppStrings.openSystemSettings) { openSystemSettings(permission) }
                        .buttonStyle(PillStyle()).padding(.top, 4)
                } else if state != .granted {
                    Button(AppStrings.grant) { Task { await setup.request(permission) } }
                        .buttonStyle(PillStyle()).padding(.top, 4)
                        .disabled(state == nil || setup.asking != nil)
                        .accessibilityLabel("\(AppStrings.grant) \(AppStrings.permission(permission))")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Theme.ink)
    }

    private var symbol: String {
        switch permission {
        case .accessibility: "cursorarrow.rays"
        case .microphone: "mic"
        case .inputMonitoring: "keyboard"
        }
    }
}

/// Status, size, progress and errors. A download starts only from its button.
struct SpeechModelView: View {
    @ObservedObject var setup: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: AppStrings.speechSource).font(.system(size: 14, weight: .semibold))
                Label(setup.speech.map(AppStrings.explanation) ?? AppStrings.checking,
                      systemImage: setup.speech == .ready ? "checkmark.circle.fill" : "waveform")
                    .font(.system(size: 13))
                    .foregroundStyle(setup.speech == .ready ? Theme.accent : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if setup.offersModelChoice {
                VStack(spacing: 8) {
                    ForEach(SpeechModel.allCases, id: \.self) { model in
                        ChoiceCard(title: AppStrings.modelName(model), detail: AppStrings.modelDetail(model),
                                   trailing: AppStrings.size(model.byteCount), isSelected: setup.speechModel == model) {
                            Task { await setup.choose(model) }
                        }
                        .disabled(setup.isDownloading)
                    }
                }
            }
            if case .downloading(let received, let total) = setup.speech {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressBar(value: total > 0 ? Double(received) / Double(total) : 0)
                    HStack {
                        Text(verbatim: AppStrings.progress(received, of: total))
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted)
                        Spacer()
                        Button(AppStrings.cancelDownload) { setup.cancelDownload() }.buttonStyle(PillStyle())
                    }
                }
            } else if setup.speech == .modelMissing {
                Button(AppStrings.downloadButton(setup.speechModel.byteCount)) { setup.startDownload() }
                    .buttonStyle(PillStyle(kind: .primary))
                Text(verbatim: AppStrings.downloadNote).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = setup.downloadProblem {
                let text = AppStrings.problem(problem)
                ProblemLine(text: "\(text.title). \(text.detail)")
            }
        }
        .foregroundStyle(Theme.ink)
    }
}

struct ProblemLine: View {
    let text: String
    var body: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "exclamationmark.circle.fill") }
            .font(.system(size: 13))
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(Theme.accent).frame(width: max(6, proxy.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel(AppStrings.download)
        .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0)).locale(Locale(identifier: "nb_NO"))))
    }
}

/// A large radio button. Selection shows as a filled mark and a thicker edge, not only a colour.
struct ChoiceCard: View {
    let title: String
    let detail: String
    var trailing: String?
    let isSelected: Bool
    let select: () -> Void
    private let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(isSelected ? Theme.accent : Theme.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                    Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let trailing {
                    Text(verbatim: trailing).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            .padding(14)
            .background(isSelected ? Theme.selected : Theme.card, in: shape)
            .overlay(shape.strokeBorder(isSelected ? Theme.accent : Theme.line, lineWidth: isSelected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

package struct InputModePicker: View {
    @ObservedObject var setup: SetupModel

    package var body: some View {
        VStack(spacing: 10) {
            ForEach(InputMode.allCases, id: \.self) { mode in
                ChoiceCard(title: AppStrings.modeTitle(mode), detail: AppStrings.modeDetail(mode),
                           isSelected: setup.mode == mode) { setup.choose(mode) }
            }
        }
    }
}

@MainActor
package final class WelcomeModel: ObservableObject {
    package enum Page: Int, Sendable, CaseIterable { case intro, mode, permissions, speech, ready }
    @Published package var page: Page
    package init(_ page: Page = .intro) { self.page = page }

    /// The model page only exists for people who chose to speak.
    package static func pages(for mode: InputMode) -> [Page] {
        mode == .voice ? Page.allCases : [.intro, .mode, .permissions, .ready]
    }

    package func move(_ offset: Int, in mode: InputMode) {
        let pages = Self.pages(for: mode)
        let index = (pages.firstIndex(of: page) ?? 0) + offset
        page = pages[min(max(0, index), pages.count - 1)]
    }
}

/// Explains first, then asks for one thing at a time. Every step can be skipped.
package struct WelcomeView: View {
    private let app: AppController
    @ObservedObject private var model: WelcomeModel
    @ObservedObject private var setup: SetupModel

    package init(app: AppController, model: WelcomeModel) {
        self.app = app
        self.model = model
        setup = app.setup
    }

    private var pages: [WelcomeModel.Page] { WelcomeModel.pages(for: setup.mode) }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch model.page {
                case .intro: intro
                case .mode: page(AppStrings.modeHeading, AppStrings.modeBody) { InputModePicker(setup: setup) }
                case .permissions: page(AppStrings.permissionHeading, AppStrings.permissionBody) { permissions }
                case .speech: page(AppStrings.modelHeading, AppStrings.modelBody) { SpeechModelView(setup: setup) }
                case .ready: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .padding(32)
        .frame(width: 560, height: 560)
        .background(Theme.page)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 26) {
            BrandSymbol().fill(Theme.accent).frame(width: 84, height: 60).padding(.top, 8).accessibilityHidden(true)
            heading(AppStrings.welcomeHeading, AppStrings.welcomeBody, size: 30)
            VStack(alignment: .leading, spacing: 18) {
                point("macbook", AppStrings.localTitle, AppStrings.localBody)
                point("viewfinder", AppStrings.previewTitle, AppStrings.previewBody)
                point("hand.raised", AppStrings.stopTitle, AppStrings.stopBody)
            }
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(setup.relevantPermissions, id: \.self) { permission in
                PermissionRow(permission: permission, setup: setup, openSystemSettings: app.openSystemSettings)
            }
            Text(verbatim: AppStrings.screenRecordingUse).font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
    }

    private var ready: some View {
        page(
            setup.canAct ? AppStrings.readyHeading : AppStrings.almostReadyHeading,
            setup.canAct ? AppStrings.readyBody : AppStrings.readyMissing
        ) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(AppStrings.examples, id: \.self) { CommandText(text: $0, size: 22).foregroundStyle(Theme.ink) }
                }
                Divider()
                KeyHelp(setup: setup)
                if let note = setup.planningNote { HintLine(text: note) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if model.page == .intro {
                EmptyView()
            } else {
                Text(verbatim: AppStrings.pageCount((pages.firstIndex(of: model.page) ?? 0) + 1, of: pages.count))
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if model.page != .intro {
                Button(AppStrings.back) { model.move(-1, in: setup.mode) }.buttonStyle(PillStyle())
            }
            if model.page == .ready {
                Button(AppStrings.finish) { app.closeWelcome() }.buttonStyle(PillStyle(kind: .primary))
            } else {
                Button(model.page == .intro ? AppStrings.begin : AppStrings.next) { model.move(1, in: setup.mode) }
                    .buttonStyle(PillStyle(kind: .primary))
            }
        }
        .padding(.top, 16)
    }

    private func page(_ title: String, _ body: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            heading(title, body, size: 24)
            content()
        }
    }

    private func heading(_ title: String, _ body: String, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.system(size: size, weight: .bold)).tracking(-0.4).foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: body).font(.system(size: 14)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func point(_ symbol: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.accent)
                .frame(width: 28, height: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(verbatim: body).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Which keys do what right now, based on what is actually active.
struct KeyHelp: View {
    @ObservedObject var setup: SetupModel

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 10) {
            if setup.mode == .voice { row(AppStrings.talkKey, AppStrings.talkKeyName(setup.talkKey)) }
            if setup.writeShortcut { row(AppStrings.writeKey, AppStrings.writeShortcutKeys) }
            row(AppStrings.stopKey, AppStrings.escapeKey)
        }
        .font(.system(size: 13))
    }

    private func row(_ name: String, _ key: String) -> some View {
        GridRow {
            Text(verbatim: name).foregroundStyle(Theme.muted)
            KeyCap(text: key)
        }
        .accessibilityElement(children: .combine)
    }
}
