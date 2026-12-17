import SwiftUI
import FreeglideCore

/// Everything the floating panel can ask for. Only `approve` needs proof of a physical click.
@MainActor
package struct OverlayActions {
    package var stop: () -> Void = {}
    package var submit: (String) -> Void = { _ in }
    package var dismiss: () -> Void = {}
    package var approve: (UUID, HumanAnswer) -> Void = { _, _ in }
    package var decline: (UUID) -> Void = { _ in }
    package var follow: (ResultNote.Remedy) -> Void = { _ in }
    package init() {}
}

/// One compact surface for the whole session, from the first partial word to the observed result.
package struct OverlayView: View {
    package static let width: CGFloat = 420
    private let state: OverlayState
    private let draft: CommandDraft
    private let actions: OverlayActions

    package init(state: OverlayState, draft: CommandDraft, actions: OverlayActions = .init()) {
        self.state = state
        self.draft = draft
        self.actions = actions
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state.phase {
            case .hidden: EmptyView()
            case .composing(let ready): ComposerView(draft: draft, ready: ready, hint: state.hint, actions: actions)
            case .listening, .transcribing: listening
            case .working(let phase): working(phase)
            case .approval(let card): ApprovalView(card: card, actions: actions)
            case .result(let note): ResultView(note: note, state: state, actions: actions)
            }
            if let hint = state.hint, !isComposing { HintLine(text: hint) }
        }
        .padding(16)
        .frame(width: Self.width, alignment: .leading)
        .modifier(FloatingSurface())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppStrings.overlayLabel)
    }

    private var isComposing: Bool { if case .composing = state.phase { true } else { false } }

    private var listening: some View {
        let isOpen = state.phase == .listening
        return HStack(alignment: .top, spacing: 12) {
            ListeningSymbol(moving: isOpen)
                .frame(width: 34, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if state.command.isEmpty {
                    Text(verbatim: isOpen ? AppStrings.listening : AppStrings.transcribing)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.ink)
                } else {
                    CommandText(text: state.command).foregroundStyle(Theme.ink)
                }
                Text(verbatim: isOpen ? AppStrings.listeningHint : AppStrings.transcribing)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .opacity(!isOpen && state.command.isEmpty ? 0 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            StopButton(action: actions.stop)
        }
    }

    private func working(_ phase: AgentPhase) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                BrandSymbol().fill(Theme.accent).frame(width: 34, height: 24).accessibilityHidden(true)
                CommandText(text: state.command)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                StopButton(action: actions.stop)
            }
            StepList(steps: state.steps)
            Text(verbatim: AppStrings.phase(phase))
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .padding(.leading, 46)
        }
    }
}

struct HintLine: View {
    let text: String
    var body: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "info.circle") }
            .font(.system(size: 12))
            .foregroundStyle(Theme.muted)
    }
}

struct StepList: View {
    let steps: [StepRow]

    var body: some View {
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                // Eight is the limit for one run. Older steps are never hidden.
                ForEach(steps) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        StepIcon(status: step.status).frame(width: 18)
                        Text(verbatim: step.title)
                            .font(.system(size: 14, weight: step.status == .active ? .semibold : .regular))
                            .foregroundStyle(Theme.ink)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(step.title), \(AppStrings.stepStatus(step.status))")
                }
            }
            .padding(.leading, 18)
        }
    }
}

/// Four shapes. Colour only repeats what the shape already says.
private struct StepIcon: View {
    let status: StepRow.Status
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(status == .confirmed || status == .active ? Theme.accent : Theme.ink)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
    }

    private var name: String {
        switch status {
        case .active: "circle.dotted"
        case .confirmed: "checkmark.circle.fill"
        case .failed: "xmark.circle"
        case .uncertain: "questionmark.diamond"
        }
    }
}

struct StopButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold))
                Text(verbatim: AppStrings.stop)
                KeyCap(text: AppStrings.escape)
            }
        }
        .buttonStyle(PillStyle())
        .fixedSize()
        .accessibilityLabel(AppStrings.stop)
        .accessibilityHint(AppStrings.stopHint)
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Theme.page, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line))
    }
}

/// The written path. The field only takes the keyboard after the target window is captured.
private struct ComposerView: View {
    @ObservedObject var draft: CommandDraft
    let ready: Bool
    let hint: String?
    let actions: OverlayActions
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                BrandSymbol().fill(Theme.accent).frame(width: 34, height: 24).accessibilityHidden(true)
                TextField(AppStrings.composerPlaceholder, text: $draft.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.ink)
                    .focused($focused)
                    .disabled(!ready)
                    .onSubmit { actions.submit(draft.text) }
                Button(AppStrings.submit) { actions.submit(draft.text) }
                    .buttonStyle(PillStyle(kind: .primary))
                    .disabled(!ready || draft.text.allSatisfy(\.isWhitespace))
            }
            Text(verbatim: hint ?? AppStrings.composerHint)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 46)
        }
        .onChange(of: ready, initial: true) { focused = ready }
    }
}

private struct ResultView: View {
    let note: ResultNote
    let state: OverlayState
    let actions: OverlayActions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if note.kind == .blocked { RiskBadge(level: .black) }
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(note.kind == .done ? Theme.accent : Theme.ink)
                    .frame(width: 34, height: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    let title = Text(verbatim: note.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                    if note.title.count > 220 || note.title.filter(\.isNewline).count > 4 {
                        ScrollView { title.frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 140)
                    } else { title }
                    if let detail = note.detail {
                        Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }
                    if !state.command.isEmpty {
                        CommandText(text: state.command, size: 13)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(2)
                            .padding(.top, 2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: actions.dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppStrings.close)
            }
            // A single step would only repeat the command above it.
            if note.kind != .done, state.steps.count > 1 { StepList(steps: state.steps) }
            if let remedy = note.remedy {
                Button(label(for: remedy)) { actions.follow(remedy) }
                    .buttonStyle(PillStyle())
                    .padding(.leading, 46)
            }
        }
    }

    private func label(for remedy: ResultNote.Remedy) -> String {
        switch remedy {
        case .rewrite: state.command.isEmpty ? AppStrings.writeInstead : AppStrings.rewrite
        case .permissions: AppStrings.openPermissions
        case .speechModel: AppStrings.openSpeech
        case .clearActivity: AppStrings.clearActivityLog
        }
    }

    private var symbol: String {
        switch note.kind {
        case .done: "checkmark.circle.fill"
        case .question: "questionmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .uncertain: "questionmark.diamond.fill"
        case .blocked: "hand.raised.fill"
        case .stopped: "stop.circle.fill"
        }
    }
}
