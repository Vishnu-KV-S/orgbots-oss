import SwiftUI

/// Talking to one bot (Flutter's `ChatScreen`). Its live head sits in the header and acts
/// out what it is doing — browsing, typing, thinking, waiting on you. Replies read
/// full-width, your messages sit in bubbles, steps fold into a live "Working" line, and
/// anything the bot needs from you appears as a card in the conversation. Your message,
/// once sent, is held at the top while the answer comes in under it.
///
/// With `conversationId`, it opens on one of the bot's threads with another agent, to read.
/// When the bot has such threads, a switcher under the header moves between "With you"
/// and each of them; the agents' threads are read only.
struct ChatView: View {
    @Environment(Session.self) private var session
    let initial: Bot
    var conversationId: String?
    var isMain: Bool

    @State private var bot: Bot
    @State private var convo: Conversation?
    /// The thread on screen: nil for the person's own chat, else one with another agent.
    @State private var thread: String?
    /// The bot's threads with other agents, for the switcher.
    @State private var peers: [ChatSummary] = []
    @State private var text = ""
    @State private var sendError: String?
    @State private var seen = -1
    @State private var models: [AiModel] = []
    @State private var pickingModel = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var voice = false
    @State private var history = false
    /// The bot's computer, open.
    @State private var watching = false
    @State private var awayFromLatest = false
    @State private var scroll = ScrollPosition(edge: .bottom)
    /// The bot was deleted from its details: leave its conversation too.
    @State private var deleted = false
    /// A question card the person put aside to type instead.
    @State private var askDismissed: String?
    /// Earlier questions being answered in a sheet.
    @State private var lateAsk: LateAsk?
    /// Your message just sent, held at the top while the answer comes in under it; and
    /// your messages from before the send, to tell it apart.
    @State private var pin: String?
    @State private var pinAfter: Set<String>?
    /// The height of the conversation's view, for the room under a held message.
    @State private var viewHeight: CGFloat = 600
    /// The height of what floats over the conversation's foot.
    @State private var foot: CGFloat = 80
    @Environment(\.dismiss) private var dismiss
    @Environment(ShellState.self) private var shell: ShellState?

    init(bot: Bot, conversationId: String? = nil, isMain: Bool = false) {
        initial = bot
        self.conversationId = conversationId
        self.isMain = isMain
        _bot = State(initialValue: bot)
        _thread = State(initialValue: conversationId)
    }

    private var readOnly: Bool { thread != nil }

    var body: some View {
        SwiftUI.Group {
            if let convo {
                content(convo)
            } else {
                LoadingState()
            }
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { threadSwitcher }
        .pageBackground()
        .task(id: bot.id) {
            while !Task.isCancelled {
                if let h = try? await session.api.conversations(bot.id) {
                    withAnimation(.smooth) { peers = h.threads }
                }
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .onAppear {
            if deleted { return dismiss() }
            if !readOnly { ChatOnScreen.shared.botId = bot.id; shell?.openChat = bot.id }
            // Back from its details: the bot as it is now.
            if convo != nil { Task { if let fresh = try? await session.api.getBot(bot.id) { bot = fresh } } }
        }
        .onDisappear { if ChatOnScreen.shared.botId == bot.id { ChatOnScreen.shared.botId = nil } }
        // A chat of this agent's reopened, started or deleted elsewhere (its details, the
        // chat list): the person's own chat starts over on the one now current.
        .onReceive(NotificationCenter.default.publisher(for: .chatsChanged)) { note in
            guard !history, thread == nil, (note.object as? String) == bot.id || note.object == nil else { return }
            text = ""
            pin = nil
            convo?.restart()
        }
        .onChange(of: thread) { _, now in
            // Its own chat on screen, or only an agent's thread: a reply banner shows then.
            if now == nil { ChatOnScreen.shared.botId = bot.id } else if ChatOnScreen.shared.botId == bot.id { ChatOnScreen.shared.botId = nil }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task {
            if convo == nil { convo = Conversation(api: session.api, botId: bot.id, conversationId: thread) }
            if let fresh = try? await session.api.getBot(bot.id) { bot = fresh }
            if let m = try? await ModelCatalog.load(session.api) { models = m }
        }
        .solidSheet(isPresented: $pickingModel) {
            ModelPickerView(models: models, modelId: bot.modelId, effort: bot.effort) { id, effort in
                pickingModel = false
                choose(modelId: id, effort: effort)
            }
            .presentationDetents([.medium, .large])
        }
        .solidSheet(item: $lateAsk) { ask in
            AskSheet(asker: bot.name, ask: ask) { await send($0, []) }
        }
        .navigationDestination(isPresented: $watching) { LiveScreenView(bot: bot) }
        .solidSheet(isPresented: $history) {
            ChatHistorySheet(bot: bot) { reopened in
                history = false
                if reopened {
                    text = ""
                    pin = nil
                    convo?.restart()
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $voice) {
            if let convo { VoiceCallView(bot: bot, conversation: convo) }
        }
    }

    // MARK: threads

    /// One pill under the header, however many agents the bot talks with: it names the
    /// thread on screen, and opens a menu of "With you" and every agent's thread, latest
    /// first (a menu scrolls; a row of segments ran out of room at three).
    @ViewBuilder private var threadSwitcher: some View {
        if !peers.isEmpty {
            let current = peers.first { $0.id == thread }
            Menu {
                Button { switchThread(nil) } label: {
                    Label { Text("With you") } icon: { if thread == nil { Icon(.check) } }
                }
                Section("With other agents") {
                    ForEach(peers) { p in
                        Button { switchThread(p.id) } label: {
                            Label {
                                Text(p.peerName ?? p.title)
                                Text("\(p.messages) message\(p.messages == 1 ? "" : "s") · \(timeAgo(p.updatedAt))")
                            } icon: { if p.id == thread { Icon(.check) } }
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Icon(.swapHoriz, size: 15).foregroundStyle(Palette.textDim)
                    Text(current.map { "With \($0.peerName ?? $0.title)" }
                         ?? "Talking with \(peers.count) agent\(peers.count == 1 ? "" : "s")")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                    Icon(.unfoldMore, size: 13).foregroundStyle(Palette.textFaint)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .menuOrder(.fixed)
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Another thread in place of this one: the person's own chat, or an agent's to read.
    private func switchThread(_ id: String?) {
        guard id != thread else { return }
        convo?.close()
        thread = id
        text = ""
        pin = nil
        pinAfter = nil
        askDismissed = nil
        convo = Conversation(api: session.api, botId: bot.id, conversationId: id)
    }

    // MARK: the conversation

    @ViewBuilder private func content(_ convo: Conversation) -> some View {
        let items = convo.items
        let waiting = convo.waiting > 0
        let mood = Look.mood(of: convo.messages, working: convo.working, waiting: convo.waiting)
        let last = items.last
        // The dots — or, while the bot writes its reply, the reply as it grows. Not under a
        // reply that has just taken the draft's place: dots popping back read as a flicker.
        let justLanded = last.map { convo.landed.contains($0.id) } ?? false
        let lastIsWork: Bool = { if case .work = last { return true }; return false }()
        let thinking = convo.draft != nil || (convo.working && !waiting && !justLanded && !lastIsWork)
        let empty = convo.loaded && items.isEmpty

        ZStack {
            if !convo.loaded {
                if let error = convo.error {
                    ChatNotice(error).padding(24)
                } else {
                    ProgressView()
                }
            } else if empty {
                ScrollView {
                    ChatWelcome(bot: bot, mood: mood, isMain: isMain)
                        .containerRelativeFrame(.vertical)
                }
                .scrollDismissesKeyboard(.interactively)
                .softEdges(top: 54, bottom: foot)
            } else {
                conversation(convo, items: items, thinking: thinking)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The conversation stays on screen when the server stops answering; this says so,
        // under the header, and goes away by itself on the next answer.
        .overlay(alignment: .top) {
            if convo.loaded, convo.error != nil {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.mini).tint(Palette.textDim)
                    Text("Can’t reach the server — reconnecting…").font(.system(size: 13)).foregroundStyle(Palette.textDim)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 16).padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: convo.loaded && convo.error != nil)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer(convo, empty: empty)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foot = $0 }
        }
        // Reading the conversation is reading it: clear the unread dot as messages land.
        .onChange(of: convo.messages.count, initial: true) { _, count in
            holdSent(convo)
            guard convo.loaded, count != seen else { return }
            seen = count
            Task { try? await session.api.markRead(bot.id) }
        }
        .onChange(of: convo.loaded) { _, loaded in
            if loaded { Task { try? await session.api.markRead(bot.id) } }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: convo.messages.last?.role == "bot" ? convo.messages.count : 0)
        // Leaving while it works: the task on the Lock Screen, if the person asked for
        // that in Settings. Back with nothing running: that view is done.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, convo.working { LiveActivities.showWork(botId: bot.id, botName: bot.name) }
            if phase == .active, !convo.working { Task { await LiveActivities.finish(botId: bot.id, purpose: "working", note: "Done") } }
        }
    }

    private func conversation(_ convo: Conversation, items: [Item], thinking: Bool) -> some View {
        let pinAt = pin.flatMap { p in items.firstIndex { $0.id == p } }
        let older = pinAt.map { items[..<$0] } ?? items[...]
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ForEach(older) { item in row(item, items: items, convo: convo) }
                if let pinAt {
                    // Your sent message held at the top, the answer coming in under it: it
                    // and everything after it are one block at least as tall as the view.
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(items[pinAt...]) { item in row(item, items: items, convo: convo) }
                        tail(convo, thinking: thinking)
                    }
                    .frame(minHeight: max(0, viewHeight - 32), alignment: .top)
                    .id("pin")
                } else {
                    tail(convo, thinking: thinking)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .animation(.spring(duration: 0.4, bounce: 0.12), value: items.map(\.id))
            .animation(.smooth(duration: 0.25), value: thinking)
        }
        .scrollPosition($scroll)
        // The message whose questions the card is asking shows its own words only.
        .environment(\.askingId, pendingAsk(convo).map(\.id).flatMap { $0 == askDismissed ? nil : $0 })
        // Any questions in the history can be answered later: the latest put aside comes
        // back to the foot; older ones open in a sheet.
        .environment(\.answerAsk, readOnly ? nil : { m, open in
            if m.id == askDismissed, pendingAsk(convo)?.id == m.id {
                withAnimation(.smooth) { askDismissed = nil }
            } else {
                let qs = AskQuestion.list(m.payload["questions"])
                lateAsk = LateAsk(id: m.id, questions: open.compactMap { qs.indices.contains($0) ? qs[$0] : nil })
            }
        })
        .environment(\.askReplies, { id in
            guard let at = convo.messages.firstIndex(where: { $0.id == id }) else { return [] }
            // The person's own messages only: another agent's message is not their answer.
            return convo.messages[(at + 1)...].filter { $0.role == "user" && $0.fromBotName.isEmpty }.map(\.content)
        })
        // A tap on the conversation, outside the composer, puts the keyboard away.
        .simultaneousGesture(TapGesture().onEnded { hideKeyboard() })
        // Your sent message held at the top: the view stays where it is as the answer grows
        // under it. Kept to the bottom otherwise, the view would slide into the room held
        // under the message and show nothing.
        .defaultScrollAnchor(pin == nil ? .bottom : .top, for: .sizeChanges)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // A turn's steps folding away shortens the conversation a lot at once; a lazy list
        // can be left scrolled past its end, blank until touched. At the newest messages,
        // stay there.
        .onChange(of: convo.working) { settleAtLatest() }
        .onChange(of: items.last?.id) { settleAtLatest() }
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentSize.height - (g.contentOffset.y + g.containerSize.height) > 400
        } action: { _, away in
            awayFromLatest = away
        }
        .onScrollGeometryChange(for: CGFloat.self) { g in
            g.containerSize.height - g.contentInsets.top - g.contentInsets.bottom
        } action: { _, h in
            viewHeight = h
        }
        .softEdges(top: 54, bottom: foot)
    }

    private func row(_ item: Item, items: [Item], convo: Conversation) -> some View {
        let live = convo.working && item.id == items.last?.id
        return ItemRow(item: item, bot: bot, conversation: convo, live: live)
            .transition(convo.landed.contains(item.id) ? .identity
                : .asymmetric(insertion: .offset(y: 10).combined(with: .opacity), removal: .opacity))
    }

    /// The dots — or the reply as the bot writes it, growing in their place.
    @ViewBuilder private func tail(_ convo: Conversation, thinking: Bool) -> some View {
        if thinking {
            if let draft = convo.draft {
                ChatStreamingText(text: draft).transition(.opacity)
            } else {
                ChatThinkingRow().transition(.offset(y: 10).combined(with: .opacity))
            }
        }
    }

    /// The foot: whatever floats over the newest messages — scroll to latest, a send
    /// error, starters on an empty chat — and the composer.
    private func footer(_ convo: Conversation, empty: Bool) -> some View {
        VStack(spacing: 8) {
            if let sendError {
                Button { withAnimation { self.sendError = nil } } label: { ChatNotice(sendError) }
                    .buttonStyle(.plain)
                    .transition(.opacity)
            }
            if empty && !readOnly { starterRow }
            // The bot's ask_user, answered with taps, as the web's question dock.
            if !readOnly, let ask = pendingAsk(convo), ask.id != askDismissed {
                AskCard(asker: bot.name, questions: ask.questions) { answer in
                    await send(answer, [])
                } onDismiss: {
                    withAnimation(.smooth) { askDismissed = ask.id }
                }
                .id(ask.id)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // Cards the bot asked for elsewhere — or, in a thread with another agent, its
            // own — answered here (D2).
            ForEach(convo.cards.filter { readOnly || !$0.here }) { card in
                ElsewhereCard(card: card, botId: bot.id, botName: bot.name) { approve in
                    await attempt(session, "Couldn’t answer that") {
                        _ = try await session.api.decide(bot.id, pendingId: card.id, decision: approve ? "once" : "deny")
                        approve ? Haptic.success() : Haptic.heavy()
                        convo.poke()
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !readOnly, !convo.queued.isEmpty {
                QueuedBanner(botName: bot.name, workingFor: convo.workingFor) {
                    await attempt(session, "Couldn’t interrupt it") {
                        try await session.api.interrupt(bot.id)
                        convo.poke()
                    }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if readOnly {
                Text("\(bot.name)’s thread with another agent. Only agents write here; you can answer its cards.")
                    .font(.system(size: 13.5)).foregroundStyle(Palette.textFaint)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 16)
            } else {
                Composer(
                    bot: bot, text: $text, working: convo.working,
                    modelLabel: modelName, modelEffort: bot.modelId == nil ? nil : bot.effort,
                    hint: bot.isMain || isMain ? "Ask about anything you run" : nil,
                    onModel: { pickingModel = true },
                    onStop: { await stop() },
                    onSend: { await send($0, $1) }
                )
                .keepsKeyboard()
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        // "Scroll to latest": floats up once you have scrolled well back, sinks away when
        // you return.
        .overlay(alignment: .top) {
            Button {
                Haptic.tap()
                withAnimation(.smooth) { scroll.scrollTo(edge: .bottom) }
            } label: {
                Icon(.arrowDownwardRounded, size: 20).foregroundStyle(Palette.text).frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Scroll to latest")
            .offset(y: awayFromLatest ? -48 : -28)
            .opacity(awayFromLatest ? 1 : 0)
            .allowsHitTesting(awayFromLatest)
            .animation(.smooth(duration: 0.25), value: awayFromLatest)
        }
        .animation(.smooth(duration: 0.25), value: sendError)
    }

    /// Starters on an empty conversation: the bot's duties, then the web app's prompts.
    private var starterRow: some View {
        let prompts: [(title: String, prompt: String)] = (bot.isMain || isMain) ? mainStarters
            : Array((bot.duties.prefix(3).map { (title: $0, prompt: "\($0): ") } + starters).prefix(5))
        return ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(Array(prompts.enumerated()), id: \.offset) { i, s in
                        Button {
                            Haptic.tap()
                            text = s.prompt
                        } label: {
                            Text(s.title).font(.system(size: 14.5, weight: .medium)).foregroundStyle(Palette.text)
                                .lineLimit(1).padding(.horizontal, 16).frame(minHeight: 48)
                        }
                        .buttonStyle(PressScale(scale: 0.95))
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .modifier(RiseIn(delay: 0.06 * Double(i)))
                    }
                }
            }
        }
        .scrollClipDisabled()
        .frame(height: 48)
    }

    private var modelName: String? {
        guard !models.isEmpty else { return nil }
        guard let id = bot.modelId, let m = models.first(where: { $0.id == id }) else { return "Auto" }
        return m.name
    }

    // MARK: the header

    @Environment(\.openDrawer) private var openDrawer

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if isMain {
            ToolbarItem(placement: .topBarLeading) {
                Button { openDrawer?() } label: { Icon(.menu) }.accessibilityLabel("Menu")
            }
        }
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink {
                BotDetailsView(bot: bot, mood: headerMood, onDeleted: {
                    // Popping the chat takes its details with it.
                    deleted = true
                    if isMain { session.setMainAgent(nil) }
                    dismiss()
                })
            } label: {
                HStack(spacing: 6) {
                    // The live head, acting out what the bot is doing.
                    Bot3D(botId: bot.id, appearance: bot.appearance, mood: headerMood, size: 40, framing: "head")
                        .allowsHitTesting(false)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(bot.name).font(.system(size: 16, weight: .semibold)).tracking(-0.3)
                            .foregroundStyle(Palette.text).lineLimit(1)
                        Text(status).font(.system(size: 12)).lineLimit(1)
                            .chatShimmer((convo?.working ?? false) && !waiting, color: waiting ? Palette.text : Palette.textFaint)
                            .id(status)
                            .transition(.opacity)
                    }
                    .animation(.easeOut(duration: 0.2), value: status)
                    // The bar sizes its leading items to the least they need: keep the name
                    // and status at their own width (long names still truncate).
                    .frame(width: 118, alignment: .leading)
                }
                .padding(.trailing, 4)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded { Haptic.tap() })
            .accessibilityLabel("About \(bot.name)")
            .accessibilityValue(status)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .sharedBackgroundVisibility(.hidden)
        // One item, both buttons joined in its capsule as Claude's header has them: two
        // separate items don't fit beside the name and the bar folds them into its
        // overflow menu, where they lose their icons and their links.
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 0) {
                if !readOnly && convo != nil {
                    Button {
                        Haptic.tap()
                        voice = true
                    } label: {
                        Icon(.phone, size: 21)
                            .frame(width: 36, height: 40).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Call \(bot.name)")
                }
                if !readOnly {
                    Button {
                        Haptic.tap()
                        history = true
                    } label: { Icon(.history, size: 21).frame(width: 36, height: 40).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chats and history")
                }
                Button {
                    Haptic.tap()
                    watching = true
                } label: { Icon(.desktopWindowsOutlined, size: 21).frame(width: 36, height: 40).contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityLabel("Watch \(bot.name)’s screen")
            }
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 4)
        }
    }

    private var waiting: Bool { (convo?.waiting ?? 0) > 0 }

    private var headerMood: String {
        guard let convo else { return Look.mood(of: bot) }
        return Look.mood(of: convo.messages, working: convo.working, waiting: convo.waiting)
    }

    private var status: String {
        if waiting { return "Needs you" }
        if let who = convo?.workingFor { return "Working for \(who)" }
        if convo?.working ?? false { return "Working…" }
        if readOnly { return "With \(peers.first { $0.id == thread }?.peerName ?? "another agent")" }
        return bot.label.isEmpty ? "Online" : bot.label
    }

    // MARK: actions

    /// Back to the newest messages after the conversation changed under the reader, when
    /// they were there already (not reading back, nothing held at the top).
    private func settleAtLatest() {
        guard pin == nil, !awayFromLatest else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard pin == nil, !awayFromLatest else { return }
            withAnimation(.smooth(duration: 0.25)) { scroll.scrollTo(edge: .bottom) }
        }
    }

    /// Your message, once it is in the transcript, is held at the top of the screen.
    private func holdSent(_ convo: Conversation) {
        guard let before = pinAfter,
              let sent = convo.messages.last(where: { $0.role == "user" && $0.fromBotName.isEmpty && !before.contains($0.id) })
        else { return }
        pinAfter = nil
        withAnimation(.easeOut(duration: 0.38)) { pin = sent.id }
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            withAnimation(.easeOut(duration: 0.38)) { scroll.scrollTo(id: "pin", anchor: .top) }
        }
    }

    /// The bot's latest message when it ends its turn with questions nobody has answered
    /// yet (nothing but its own steps since), and those questions.
    private func pendingAsk(_ convo: Conversation) -> (id: String, questions: [AskQuestion])? {
        guard !convo.working,
              let m = convo.messages.last(where: { $0.role != "activity" && $0.role != "system" }),
              m.role == "bot", m.payload["kind"].string == "ask_user"
        else { return nil }
        let questions = AskQuestion.list(m.payload["questions"])
        return questions.isEmpty ? nil : (m.id, questions)
    }

    private func send(_ text: String, _ attachments: [Attachment]) async -> Bool {
        withAnimation { sendError = nil }
        pinAfter = Set((convo?.messages ?? []).filter { $0.role == "user" }.map(\.id))
        do {
            let sent = try await session.api.sendMessage(bot.id, text: text, attachments: attachments.map(\.id))
            if !sent.admitted, let reason = sent.refusalReason { withAnimation { sendError = reason } }
            convo?.poke()
            withAnimation(.smooth) { scroll.scrollTo(edge: .bottom) }
            return true
        } catch {
            pinAfter = nil
            withAnimation { sendError = error.localizedDescription }
            return false
        }
    }

    private func stop() async {
        do {
            try await session.api.stopBot(bot.id)
            convo?.poke()
        } catch {
            withAnimation { sendError = error.localizedDescription }
        }
    }

    private func choose(modelId: String?, effort: String?) {
        guard modelId != bot.modelId || effort != bot.effort else { return }
        let before = bot
        bot.modelId = modelId
        bot.effort = effort
        Task {
            do { try await session.api.chooseModel(bot.id, modelId: modelId, effort: effort) } catch {
                bot = before
                session.say(error.localizedDescription)
            }
        }
    }
}

/// An empty conversation: the bot's live head, a greeting and what it is for, centred in
/// the room between the header and the composer, as Claude's is.
private struct ChatWelcome: View {
    var bot: Bot
    var mood: String
    var isMain: Bool

    var body: some View {
        let main = bot.isMain || isMain
        let lead = main ? "I know every project, agent and file you run." : (bot.mission.isEmpty ? bot.description : bot.mission)
        VStack(spacing: 0) {
            Bot3D(botId: bot.id, appearance: bot.appearance, mood: mood, size: 150, interactive: true)
            Text(main ? "What shall we work on?" : "What can I do for you?")
                .font(.display(34)).multilineTextAlignment(.center).foregroundStyle(Palette.text)
                .padding(.top, 14)
            if !lead.isEmpty {
                Text(lead).font(.system(size: 15.5)).lineSpacing(5).foregroundStyle(Palette.textFaint)
                    .multilineTextAlignment(.center).lineLimit(4)
                    .padding(.top, 10)
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity)
        .riseIn()
    }
}

/// The bot's history: a new chat, its chats with the person to go back to (swipe or hold
/// one to delete it, or delete them all at the foot), and — apart from them — what other
/// agents said to it, to read.
struct ChatHistorySheet: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    var bot: Bot
    /// Called with true when the current chat changed (new or reopened).
    var onDone: (Bool) -> Void
    @State private var history: ChatHistory?
    @State private var error: String?
    /// The chat asked about before it is deleted, or every chat.
    @State private var deleting: ChatSummary?
    @State private var deletingAll = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    AsyncButton(action: { await open(nil) }) {
                        Label { Text("New chat") } icon: { Icon(.newChat) }.foregroundStyle(Palette.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let history {
                    Section {
                        ForEach(history.chats) { c in
                            AsyncButton(action: { await open(c) }) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.title.isEmpty ? "Chat" : c.title).foregroundStyle(Palette.text).lineLimit(1)
                                        if !c.last.isEmpty { Text(preview(c.last)).font(.caption).foregroundStyle(Palette.textFaint).lineLimit(1) }
                                    }
                                    Spacer()
                                    Text(timeAgo(c.updatedAt)).font(.caption).foregroundStyle(Palette.textFaint)
                                    Icon(c.current ? .check : .chatBubbleOutline, size: 18).foregroundStyle(c.current ? Palette.text : Palette.textFaint)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { deleting = c } label: {
                                    Label { Text("Delete") } icon: { Icon(.deleteOutline) }
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) { deleting = c } label: {
                                    Label { Text("Delete chat") } icon: { Icon(.deleteOutline) }
                                }
                            }
                        }
                    }
                    if history.chats.contains(where: { $0.messages > 0 }) {
                        Section {
                            Button(role: .destructive) { deletingAll = true } label: {
                                Label { Text("Delete all chats") } icon: { Icon(.deleteOutline) }
                                    .foregroundStyle(Palette.danger).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } footer: {
                            Text("Deletes every message in your chats with \(bot.name). What it has learned stays in its memory.")
                        }
                    }
                    // One thread per agent it works with, by name, instead of one "Between agents".
                    if !history.threads.isEmpty {
                        Section("With other agents") {
                            ForEach(history.threads) { thread in
                                NavigationLink {
                                    ChatView(bot: bot, conversationId: thread.id)
                                } label: {
                                    Label { Text("\(thread.title) · \(thread.messages) messages") } icon: { Icon(.bots) }
                                        .foregroundStyle(Palette.text)
                                }
                            }
                        }
                    }
                } else if let error {
                    ChatNotice(error).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Chats with \(bot.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { dismiss() } label: { Icon(.close) }.accessibilityLabel("Close") } }
        }
        .task { await load() }
        .confirmationDialog("Delete this chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { chat in
            Button("Delete chat", role: .destructive) { Task { await delete(chat) } }
        } message: { chat in
            Text("“\(chat.title.isEmpty ? "Chat" : chat.title)” and everything said in it will be deleted. This can’t be undone.")
        }
        .confirmationDialog("Delete all chats with \(bot.name)?", isPresented: $deletingAll, titleVisibility: .visible) {
            Button("Delete all chats", role: .destructive) { Task { await deleteAll() } }
        } message: {
            Text("Every chat and everything said in them will be deleted. This can’t be undone.")
        }
    }

    private func load() async {
        do { history = try await session.api.conversations(bot.id) } catch { self.error = error.localizedDescription }
    }

    private func delete(_ chat: ChatSummary) async {
        do {
            try await session.api.deleteConversation(bot.id, chat.id)
            NotificationCenter.default.post(name: .chatsChanged, object: bot.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if chat.current {
                // The chat on screen is gone: the conversation starts over, empty.
                onDone(true)
            } else {
                withAnimation(.smooth) { history?.chats.removeAll { $0.id == chat.id } }
            }
        } catch {
            session.say(error.localizedDescription)
        }
    }

    private func deleteAll() async {
        do {
            let (deleted, kept) = try await session.api.deleteConversations(bot.id)
            NotificationCenter.default.post(name: .chatsChanged, object: bot.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if kept != nil { session.say("Deleted \(deleted) chat\(deleted == 1 ? "" : "s"). The one \(bot.name) is working in is kept.") }
            onDone(true)
        } catch {
            session.say(error.localizedDescription)
        }
    }

    private func open(_ chat: ChatSummary?) async {
        if let chat, chat.current { return onDone(false) }
        do {
            if let chat { try await session.api.openConversation(bot.id, chat.id) } else { try await session.api.newConversation(bot.id) }
            NotificationCenter.default.post(name: .chatsChanged, object: bot.id)
            Haptic.tap()
            onDone(true)
        } catch {
            session.say(error.localizedDescription)
        }
    }
}

extension Notification.Name {
    /// A bot's chats changed (deleted, made, reopened): lists of them load again.
    static let chatsChanged = Notification.Name("orgbots.chatsChanged")
}

/// The agent whose own chat with the person is on screen, if one is: its replies need no
/// banner, they are right there. Set by the chat as it shows and cleared as it goes.
@MainActor
final class ChatOnScreen {
    static let shared = ChatOnScreen()
    var botId: String?
}
