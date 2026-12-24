import SwiftUI
import Speech
import UniformTypeIdentifiers

enum NavigationTab: String, CaseIterable, Identifiable {
    case sound = "Sound Studio"
    case shake = "Shake Seismo"
    case settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .sound: return "waveform.badge.mic"
        case .shake: return "waveform.path.ecg"
        case .settings: return "gearshape.fill"
        }
    }
}

public struct ContentView: View {
    @StateObject private var audioEngine = AudioWaveformEngine.shared
    @StateObject private var speechService = SpeechTranscriptionService.shared
    @StateObject private var summarizer = SummarizationService.shared
    @StateObject private var classifier = AudioClassifierService.shared

    @State private var activeTab: NavigationTab = .sound
    @State private var visualizerStyle: VisualizerStyle = .jarvisWave
    /// The user's own version of the transcript; nil while nothing has been edited.
    @State private var draft: TranscriptDraft?
    @State private var showingCopiedToast = false
    @State private var showingClearConfirmation = false
    @State private var showingDiscardEditsConfirmation = false
    @State private var showingExporter = false
    @State private var transcriptionViewMode: Int = 0 // 0: Segment Cards, 1: Text Editor
    @State private var isApiKeyLocked: Bool = true
    @State private var showingUnlockAlert: Bool = false

    public init() {}

    public var body: some View {
        NavigationSplitView {
            // Sidebar Navigation
            VStack(alignment: .leading, spacing: 14) {
                // App Brand with wave-sound.png
                HStack(spacing: 12) {
                    Image("WaveSound")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 38, height: 38)
                        .cornerRadius(8)
                        .shadow(color: .cyan.opacity(0.4), radius: 6)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Shake & Sound")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                        Text("Transcripts & Input Activity")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)

                Divider()
                    .padding(.horizontal, 12)

                // Tab Buttons
                VStack(spacing: 6) {
                    ForEach(NavigationTab.allCases) { tab in
                        Button {
                            activeTab = tab
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 14, weight: .medium))
                                    .frame(width: 20)
                                    .foregroundColor(activeTab == tab ? .cyan : .secondary)

                                Text(tab.rawValue)
                                    .font(.system(size: 13, weight: activeTab == tab ? .semibold : .regular))
                                    .foregroundColor(activeTab == tab ? .primary : .secondary)

                                Spacer()

                                if tab == .sound && speechService.isTranscribing {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 8, height: 8)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(activeTab == tab ? Color.white.opacity(0.1) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)

                Spacer()

                // Mini System Info in Sidebar Footer
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Circle()
                            .fill(speechService.isTranscribing ? Color.green : Color.gray.opacity(0.6))
                            .frame(width: 6, height: 6)
                        Text(speechService.isTranscribing ? "음성 인식 중" : "준비됨")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }

                    if speechService.currentLivePitchHz > 60 {
                        Text("피치: \(Int(speechService.currentLivePitchHz)) Hz")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.cyan)
                    }

                    Text(speechService.detectedLanguageDisplayName)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.green)

                    if speechService.isTranscribing {
                        Text("소리: \(classifier.currentSoundLabel)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(classifier.isNoiseDetected ? .orange : .secondary)
                    }
                }
                .padding(12)
                .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
            }
            .frame(minWidth: 210, maxWidth: 240)
            .background(Color(red: 0.06, green: 0.07, blue: 0.10))
        } detail: {
            ZStack {
                Color(red: 0.02, green: 0.03, blue: 0.05).ignoresSafeArea()

                Group {
                    switch activeTab {
                    case .sound:
                        soundStudioView
                    case .shake:
                        SeismoView()
                    case .settings:
                        settingsView
                    }
                }

                // Copied Toast Notification
                if showingCopiedToast {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                            Text("클립보드에 복사되었습니다!")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
                        .shadow(radius: 10)
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
        }
        .onChange(of: speechService.segments) { _, segments in
            draft?.reconcile(with: segments)
        }
        .confirmationDialog("전사 내용을 모두 지울까요?", isPresented: $showingClearConfirmation) {
            Button("모두 지우기", role: .destructive) {
                speechService.clearTranscript()
                draft = nil
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("직접 고친 내용도 함께 지워지며 되돌릴 수 없습니다.")
        }
        .confirmationDialog("고친 내용을 버리고 인식된 원문으로 돌아갈까요?", isPresented: $showingDiscardEditsConfirmation) {
            Button("고친 내용 버리기", role: .destructive) { draft = nil }
            Button("취소", role: .cancel) {}
        }
        .fileExporter(
            isPresented: $showingExporter,
            document: PlainTextFile(text: currentCombinedTranscript),
            contentType: .plainText,
            defaultFilename: "transcript"
        ) { result in
            if case .failure(let error) = result {
                speechService.errorMessage = "저장하지 못했습니다: \(error.localizedDescription)"
            }
        }
        .alert("API 키 잠금 해제 확인", isPresented: $showingUnlockAlert) {
            Button("잠금 해제", role: .destructive) {
                isApiKeyLocked = false
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("잠금은 실수로 키를 바꾸는 것만 막습니다.")
        }
    }

    // MARK: - Sound Studio View
    private var soundStudioView: some View {
        ScrollView {
            VStack(spacing: 18) {
                // 1. Jarvis / Siri Waveform Hero Visualizer
                SoundVisualizerView(audioEngine: audioEngine, selectedStyle: $visualizerStyle)

                // 2. Notice for coughs, typing and similar sounds
                if classifier.isNoiseDetected {
                    HStack(spacing: 8) {
                        Image(systemName: "ear")
                            .foregroundColor(.orange)
                        Text("소음 감지:")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.orange)
                        Text(classifier.currentSoundLabel)
                            .font(.system(size: 12))
                            .foregroundColor(.white)
                        Spacer()
                        Text("표시만 하며 전사에서 제거하지는 않습니다")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.4), lineWidth: 1))
                }

                // 3. Recording & Language Action Bar
                HStack(spacing: 12) {
                    // Record / Stop Main Button
                    Button {
                        toggleRecording()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: speechService.isTranscribing ? "stop.circle.fill" : "mic.circle.fill")
                                .font(.system(size: 16, weight: .bold))
                            Text(speechService.isTranscribing ? "음성 인식 중지" : "마이크 녹음 및 전사 시작")
                                .font(.system(size: 13, weight: .bold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(speechService.isTranscribing ? .red : .cyan)
                    .disabled(speechService.isStarting)

                    // Language Mode Badge (Fixed or Auto)
                    HStack(spacing: 6) {
                        Image(systemName: speechService.selectedLocale == .auto ? "globe.badge.chevron.backward" : "checkmark.seal.fill")
                            .foregroundColor(speechService.selectedLocale == .auto ? .cyan : .green)
                        Text(speechService.detectedLanguageDisplayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.06), in: Capsule())
                    .overlay(Capsule().stroke(speechService.selectedLocale == .auto ? Color.cyan.opacity(0.3) : Color.green.opacity(0.5), lineWidth: 1))

                    Spacer()

                    // Recognition Language Picker
                    Picker("", selection: Binding(
                        get: { speechService.selectedLocale },
                        set: { speechService.setLocale($0) }
                    )) {
                        ForEach(SupportedLocale.allCases) { loc in
                            Text(loc.displayName).tag(loc)
                        }
                    }
                    .frame(width: 210)

                    // Clear Button
                    Button {
                        showingClearConfirmation = true
                    } label: {
                        Label("지우기", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .disabled(currentCombinedTranscript.isEmpty && speechService.currentLiveText.isEmpty)
                }

                // 4. Speakers, told apart by average pitch
                HStack(spacing: 10) {
                    Label("화자 (평균 음높이):", systemImage: "person.wave.2.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.cyan)

                    ForEach(1...3, id: \.self) { id in
                        let profile = speechService.pitchProfiles[id]
                        Button {
                            speechService.selectSpeaker(id: id)
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(speakerColor(id))
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(speechService.speakerNames[id] ?? "화자 \(id)")
                                        .font(.system(size: 11, weight: speechService.currentSpeakerId == id ? .bold : .medium))
                                    Text(profile?.pitchDescription ?? "대기 중")
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(speechService.currentSpeakerId == id ? Color.white.opacity(0.18) : Color.white.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(speechService.currentSpeakerId == id ? speakerColor(id) : Color.clear, lineWidth: 1.2)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if audioEngine.isRunning {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.path")
                                .foregroundColor(speechService.currentLivePitchHz > 60 ? .green : .secondary)
                            Text(speechService.currentLivePitchHz > 60 ? "피치: \(Int(speechService.currentLivePitchHz)) Hz" : "음성 대기")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundColor(speechService.currentLivePitchHz > 60 ? .green : .secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.05), in: Capsule())
                    }

                    Toggle("음높이로 자동 전환", isOn: $speechService.switchesSpeakerByPitch)
                        .toggleStyle(.switch)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))

                // Error Message if any
                if let err = speechService.errorMessage ?? classifier.errorMessage ?? summarizer.errorMessage {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.yellow)
                        Text(err)
                            .font(.system(size: 12))
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                // 5. Main Workspace: Transcription (Left) & AI Summarizer (Right)
                HStack(alignment: .top, spacing: 18) {
                    // Left Card: Live Transcription with Speaker Tags & Language Badges
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("화자별 실시간 전사 (Transcript)", systemImage: "text.bubble.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.cyan)

                            Spacer()

                            // View Mode Toggle (Segment Cards vs Raw Text)
                            Picker("", selection: $transcriptionViewMode) {
                                Image(systemName: "bubble.left.and.bubble.right.fill").tag(0)
                                Image(systemName: "pencil.line").tag(1)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 80)

                            let currentText = currentCombinedTranscript
                            Text("\(currentText.split(separator: " ").count)단어 / \(currentText.count)자")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.secondary)

                            Button {
                                copyToClipboard(currentCombinedTranscript)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.plain)
                            .help("전사 내용 복사")

                            Button {
                                showingExporter = true
                            } label: {
                                Label("저장", systemImage: "square.and.arrow.down")
                                    .font(.system(size: 11))
                            }
                            .help("전사 내용을 텍스트 파일로 저장")
                            .disabled(currentCombinedTranscript.isEmpty)
                        }

                        // Display Mode 0: segment cards
                        if transcriptionViewMode == 0 {
                            ZStack(alignment: .topLeading) {
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color(red: 0.04, green: 0.06, blue: 0.10))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))

                                if speechService.segments.isEmpty && speechService.currentLiveText.isEmpty {
                                    VStack(alignment: .center, spacing: 8) {
                                        Image(systemName: "mic.badge.plus")
                                            .font(.system(size: 28))
                                            .foregroundColor(.cyan.opacity(0.4))
                                        Text("마이크 녹음을 시작하면 말한 내용이 여기에 기록됩니다.\n화자는 음높이로 추정하며, 위에서 직접 고를 수도 있습니다.")
                                            .font(.system(size: 12))
                                            .foregroundColor(.secondary.opacity(0.7))
                                            .multilineTextAlignment(.center)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .padding(.top, 60)
                                } else {
                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 10) {
                                            ForEach(speechService.segments) { seg in
                                                VStack(alignment: .leading, spacing: 6) {
                                                    HStack(spacing: 8) {
                                                        Circle()
                                                            .fill(speakerColor(seg.speakerId))
                                                            .frame(width: 8, height: 8)
                                                        Text(seg.speakerName)
                                                            .font(.system(size: 12, weight: .bold))
                                                            .foregroundColor(speakerColor(seg.speakerId))

                                                        if let pitch = seg.speakerPitchHz, pitch > 60 {
                                                            Text("\(Int(pitch)) Hz")
                                                                .font(.system(size: 10, design: .monospaced))
                                                                .foregroundColor(.secondary)
                                                                .padding(.horizontal, 6)
                                                                .padding(.vertical, 2)
                                                                .background(Color.white.opacity(0.06), in: Capsule())
                                                        }

                                                        Spacer()

                                                        // Language Badge per segment
                                                        Text(seg.detectedLanguage)
                                                            .font(.system(size: 10, weight: .semibold))
                                                            .foregroundColor(.white)
                                                            .padding(.horizontal, 8)
                                                            .padding(.vertical, 2)
                                                            .background(Color.white.opacity(0.08), in: Capsule())

                                                        Text(TranscriptFormat.clockTime(seg.timestamp))
                                                            .font(.system(size: 10, design: .monospaced))
                                                            .foregroundColor(.secondary)
                                                    }

                                                    Text(seg.text)
                                                        .font(.system(size: 13))
                                                        .foregroundColor(.white.opacity(0.95))
                                                        .textSelection(.enabled)
                                                }
                                                .padding(12)
                                                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(speakerColor(seg.speakerId).opacity(0.2), lineWidth: 1))
                                            }

                                            // Live utterance preview
                                            if !speechService.currentLiveText.isEmpty {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    HStack(spacing: 8) {
                                                        Circle()
                                                            .fill(speakerColor(speechService.currentSpeakerId))
                                                            .frame(width: 8, height: 8)
                                                        Text(speechService.speakerNames[speechService.currentSpeakerId] ?? "화자 \(speechService.currentSpeakerId)")
                                                            .font(.system(size: 12, weight: .bold))
                                                            .foregroundColor(speakerColor(speechService.currentSpeakerId))

                                                        Text("말하는 중...")
                                                            .font(.system(size: 10, weight: .semibold))
                                                            .foregroundColor(.cyan)

                                                        Spacer()

                                                        Text(speechService.detectedLanguageDisplayName)
                                                            .font(.system(size: 10))
                                                            .foregroundColor(.secondary)
                                                    }

                                                    Text(speechService.currentLiveText)
                                                        .font(.system(size: 13, weight: .medium))
                                                        .foregroundColor(.cyan.opacity(0.9))
                                                }
                                                .padding(12)
                                                .background(Color.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.4), lineWidth: 1))
                                            }
                                        }
                                        .padding(10)
                                    }
                                }
                            }
                            .frame(minHeight: 280)
                        } else {
                            // Display Mode 1: Raw Editable Text Area
                            ZStack(alignment: .topLeading) {
                                TextEditor(text: Binding(
                                    get: { currentCombinedTranscript },
                                    set: { newText in
                                        guard newText != currentCombinedTranscript else { return }
                                        if draft == nil {
                                            draft = TranscriptDraft(text: newText, segments: speechService.segments)
                                        } else {
                                            draft?.edit(newText)
                                        }
                                    }
                                ))
                                .font(.system(size: 13, design: .default))
                                .lineSpacing(4)
                                .padding(8)
                                .scrollContentBackground(.hidden)
                                .background(Color(red: 0.04, green: 0.06, blue: 0.10))
                                .cornerRadius(12)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))

                                if currentCombinedTranscript.isEmpty {
                                    Text("전사 내용이 없습니다. 직접 입력할 수도 있습니다.")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary.opacity(0.6))
                                        .padding(16)
                                        .allowsHitTesting(false)
                                }
                            }
                            .frame(minHeight: 280)

                            if !speechService.currentLiveText.isEmpty {
                                Text("말하는 중: \(speechService.currentLiveText)")
                                    .font(.system(size: 12))
                                    .foregroundColor(.cyan)
                            }
                        }

                        if draft != nil {
                            HStack {
                                Text("직접 고친 내용이 복사, 저장, 요약에 쓰입니다. 새로 인식된 말은 끝에 추가됩니다.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button("원문으로 되돌리기") { showingDiscardEditsConfirmation = true }
                                    .font(.system(size: 11))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    // Right Card: AI Summarizer & Executive Brief
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("요약", systemImage: "sparkles")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.purple)

                            Spacer()

                            // Engine picker
                            Picker("", selection: $summarizer.selectedEngine) {
                                ForEach(SummarizerEngine.allCases) { engine in
                                    Text(engine.rawValue).tag(engine)
                                }
                            }
                            .frame(width: 250)
                        }

                        // Summarize Action Bar
                        HStack {
                            Button {
                                Task {
                                    await summarizer.summarize(
                                        transcript: currentCombinedTranscript,
                                        languageHint: speechService.detectedLanguageDisplayName
                                    )
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if summarizer.isSummarizing {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("요약 분석 중...")
                                    } else {
                                        Image(systemName: "wand.and.stars")
                                        Text("요약하기")
                                    }
                                }
                                .font(.system(size: 12, weight: .bold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.purple)
                            .disabled(currentCombinedTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || summarizer.isSummarizing)

                            Spacer()

                            if let summary = summarizer.currentSummary {
                                Button {
                                    copyToClipboard(summary)
                                } label: {
                                    Label("마크다운 복사", systemImage: "doc.on.doc")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        Text(summarizer.selectedEngine.geminiModel == nil
                             ? "이 Mac에서만 처리하며 아무것도 전송하지 않습니다."
                             : "요약하기를 누르면 전사 내용 전체가 Google Gemini 서버로 전송됩니다.")
                            .font(.system(size: 11))
                            .foregroundColor(summarizer.selectedEngine.geminiModel == nil ? .secondary : .orange)

                        if let usage = summarizer.lastTokenUsage {
                            Text("마지막 Gemini 요청: \(usage.totalTokens.formatted()) 토큰 (입력 \(usage.promptTokens.formatted()), 출력 \(usage.outputTokens.formatted()))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }

                        // Summary Display Area
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(red: 0.04, green: 0.05, blue: 0.09))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.purple.opacity(0.3), lineWidth: 1))

                            ScrollView {
                                VStack(alignment: .leading, spacing: 12) {
                                    if let summary = summarizer.currentSummary {
                                        Text(Self.styled(summary))
                                            .font(.system(size: 13))
                                            .lineSpacing(4)
                                            .textSelection(.enabled)
                                    } else {
                                        VStack(alignment: .center, spacing: 10) {
                                            Image(systemName: "brain.head.profile")
                                                .font(.system(size: 32))
                                                .foregroundColor(.purple.opacity(0.4))
                                            Text("'요약하기'를 누르면\n핵심 문장, 화자별 발언, 자주 나온 단어가 표시됩니다.")
                                                .font(.system(size: 12))
                                                .foregroundColor(.secondary)
                                                .multilineTextAlignment(.center)
                                        }
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .padding(.top, 60)
                                    }
                                }
                                .padding(16)
                            }
                        }
                        .frame(minHeight: 280)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(20)
        }
    }

    // MARK: - Settings View
    private var settingsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("설정")
                    .font(.system(size: 18, weight: .bold))

                // Gemini API Configuration (.env integration)
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Image(systemName: "key.fill")
                            .foregroundColor(.orange)
                        Text("Google Gemini API 키 (선택 사항)")
                            .font(.system(size: 14, weight: .bold))
                        Spacer()
                    }

                    Text("Gemini로 요약할 때만 필요합니다. 키는 암호화되지 않은 상태로 이 앱의 환경설정에 저장되며, Google 서버로 요청을 보낼 때만 사용됩니다.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    if summarizer.isKeyFromEnvironment {
                        Label("환경 변수 또는 .env 파일의 GEMINI_API_KEY를 사용 중입니다.", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(.green)
                    }

                    // Lock against accidental changes
                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: isApiKeyLocked ? "lock.fill" : "lock.open.trianglebadge.exclamationmark.fill")
                                .foregroundColor(isApiKeyLocked ? .green : .orange)
                            Text(isApiKeyLocked ? "잠김 (실수로 바뀌는 것을 방지)" : "수정 중")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(isApiKeyLocked ? .green : .orange)
                        }

                        Spacer()

                        Button {
                            if isApiKeyLocked {
                                showingUnlockAlert = true
                            } else {
                                isApiKeyLocked = true
                            }
                        } label: {
                            Label(isApiKeyLocked ? "잠금 해제 (Unlock)" : "지금 다시 잠금 (Lock)",
                                  systemImage: isApiKeyLocked ? "lock.open.fill" : "lock.fill")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isApiKeyLocked ? .secondary : .orange)
                    }
                    .padding(8)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                    // Protected Field Container
                    if isApiKeyLocked {
                        HStack {
                            Image(systemName: "shield.checkered")
                                .foregroundColor(.green)
                            Text(summarizer.geminiApiKey.isEmpty ? "키 없음" : "키 저장됨")
                                .font(.system(size: 13, weight: .heavy, design: .monospaced))
                                .foregroundColor(.white.opacity(0.6))
                                .textSelection(.disabled)

                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.green.opacity(0.3), lineWidth: 1))
                        .allowsHitTesting(false)
                    } else {
                        HStack {
                            SecureField("Gemini API Key 직접 입력", text: $summarizer.geminiApiKey)
                                .textFieldStyle(.roundedBorder)

                            if !summarizer.geminiApiKey.isEmpty {
                                Button("지우기") {
                                    summarizer.geminiApiKey = ""
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    // Token Usage Session Summary
                    if summarizer.sessionTotalTokens > 0 {
                        HStack {
                            Image(systemName: "chart.bar.xaxis")
                                .foregroundColor(.cyan)
                            Text("현재 세션 누적 토큰 사용량: \(summarizer.sessionTotalTokens.formatted()) 토큰")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.white)
                            Spacer()
                        }
                        .padding(8)
                        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(16)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))

                // Speakers
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "person.2.wave.2.fill")
                            .foregroundColor(.cyan)
                        Text("음높이로 화자 나누기")
                            .font(.system(size: 14, weight: .bold))
                    }

                    Text("화자마다 평균 음높이 하나만 비교합니다. 말이 잠시 멈춘 뒤 다른 화자의 평균에 가까운 목소리가 들리면 그 화자로 바꿉니다. 음높이가 비슷한 사람은 구분하지 못하며, 목소리로 신원을 확인하지 않습니다.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    Toggle("음높이로 화자 자동 전환", isOn: $speechService.switchesSpeakerByPitch)
                        .toggleStyle(.switch)
                }
                .padding(16)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))

                // Noise & Cough Filter Settings
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "waveform.badge.magnifyingglass")
                            .foregroundColor(.cyan)
                        Text("기침, 키보드 등 소음 알림 (Apple SoundAnalysis)")
                            .font(.system(size: 14, weight: .bold))
                    }

                    Text("녹음 중에 기침, 재채기, 박수, 타자 소리 등이 들리면 알려 줍니다. 알림만 하며 소리나 전사 내용을 바꾸지 않습니다. 분류는 이 Mac 안에서 이루어지고, 설정은 다음 녹음부터 적용됩니다.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    Toggle("소음 알림 사용", isOn: $classifier.isDetectionEnabled)
                        .toggleStyle(.switch)
                }
                .padding(16)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))

                // Apple Speech & Local AI Engine Info
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "applelogo")
                            .foregroundColor(.white)
                        Text("음성 인식과 권한")
                            .font(.system(size: 14, weight: .bold))
                    }

                    Text("기본 설정에서는 이 Mac 안에서 인식할 수 있는 언어만 사용합니다. 아래를 켜면 나머지 언어도 쓸 수 있지만, 그 언어의 음성은 인식을 위해 Apple 서버로 전송됩니다. 녹음은 파일로 저장되지 않습니다.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)

                    Toggle("기기 안에서 인식할 수 없으면 Apple 서버 사용 허용", isOn: $speechService.allowsServerRecognition)
                        .toggleStyle(.switch)

                    if let onDevice = speechService.recognizesOnDevice {
                        Text(onDevice ? "현재 녹음: 이 Mac에서 인식 중" : "현재 녹음: Apple 서버에서 인식 중")
                            .font(.system(size: 12))
                            .foregroundColor(onDevice ? .green : .orange)
                    }

                    HStack(spacing: 20) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("마이크 권한 상태")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Text(speechService.microphoneAuthorization == .authorized ? "승인됨" : "승인되지 않음")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(speechService.microphoneAuthorization == .authorized ? .green : .yellow)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("음성 인식 권한 상태")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Text(speechService.speechAuthorization == .authorized ? "승인됨" : "승인되지 않음")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(speechService.speechAuthorization == .authorized ? .green : .yellow)
                        }
                    }
                }
                .padding(16)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(24)
        }
        .onAppear { speechService.refreshAuthorization() }
    }

    // MARK: - Helpers
    /// Shows bold and code spans of a summary. Links are taken out: they could come from the
    /// transcript or the model and lead anywhere.
    private static func styled(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var text = try? AttributedString(markdown: markdown, options: options) else {
            return AttributedString(markdown)
        }
        for run in text.runs where run.link != nil { text[run.range].link = nil }
        return text
    }

    private var currentCombinedTranscript: String {
        draft?.text ?? TranscriptFormat.render(speechService.segments)
    }

    private func speakerColor(_ id: Int) -> Color {
        switch id {
        case 1: return .cyan
        case 2: return .purple
        case 3: return .orange
        default: return .green
        }
    }

    private func toggleRecording() {
        if speechService.isTranscribing {
            speechService.stopTranscription()
        } else {
            Task {
                do {
                    try await speechService.startTranscription(audioEngine: audioEngine)
                } catch {
                    speechService.errorMessage = "녹음을 시작하지 못했습니다: \(error.localizedDescription)"
                }
            }
        }
    }

    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        withAnimation {
            showingCopiedToast = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            withAnimation {
                showingCopiedToast = false
            }
        }
    }
}

private struct PlainTextFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

#Preview {
    ContentView()
}
