import Foundation
import AVFoundation
import ScreenCaptureKit
import Speech
import CoreAudio
import AudioToolbox

struct TranscriptLine: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let time: Double
    let end: Double
    var text: String
    var speaker = ""
}

private final class VoiceResampler {
    private var converter: AVAudioConverter?
    func convert(_ input: AVAudioPCMBuffer, to target: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if input.format == target { return input }
        if converter?.inputFormat != input.format || converter?.outputFormat != target {
            converter = AVAudioConverter(from:input.format,to:target)
        }
        let frames = ceil(Double(input.frameLength) * target.sampleRate / input.format.sampleRate) + 64
        guard let converter,let output = AVAudioPCMBuffer(pcmFormat:target,frameCapacity:AVAudioFrameCount(frames)) else {
            throw ToolProblem("无法转换输入音频格式。")
        }
        var error: NSError?, sent = false
        let status = converter.convert(to:output,error:&error) { _,flag in
            if sent { flag.pointee = .noDataNow; return nil }
            sent = true; flag.pointee = .haveData
            return input
        }
        if let error { throw error }
        if status == .error { throw ToolProblem("音频重采样失败。") }
        return output
    }
}

// 分离录音与识别。即使模型不可用或识别中断，仍可保存、回听和重试。
protocol LocalTranscription: AnyObject, Sendable {
    func push(_ chunk: AVAudioPCMBuffer) throws
    func finish() async throws
    func cancel()
}

@available(macOS 26, *)
final class AppleTranscription: LocalTranscription, @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let source: AsyncStream<AnalyzerInput>.Continuation
    private let convert = VoiceResampler()
    private var listener: Task<Void,Error>?
    private let stream: AsyncStream<AnalyzerInput>
    private init(module: any SpeechModule,format:AVAudioFormat) {
        self.format = format
        analyzer = SpeechAnalyzer(modules:[module])
        (stream,source) = AsyncStream.makeStream(of:AnalyzerInput.self,bufferingPolicy:.bufferingOldest(1800))
    }
    typealias Callback = @Sendable (TranscriptLine,Bool) -> Void
    private static func modules(locale:Locale,dictation:Bool) async throws -> (SpeechTranscriber?,DictationTranscriber?,any SpeechModule) {
        let transcriber: SpeechTranscriber?
        let fallback: DictationTranscriber?
        let module: any SpeechModule
        if !dictation, SpeechTranscriber.isAvailable,let match = await SpeechTranscriber.supportedLocale(equivalentTo:locale) {
            let t = SpeechTranscriber(locale:match,preset:.timeIndexedProgressiveTranscription)
            transcriber = t; fallback = nil; module = t
        } else if let match = await DictationTranscriber.supportedLocale(equivalentTo:locale) {
            let t = DictationTranscriber(locale:match,preset:.progressiveLongDictation)
            transcriber = nil; fallback = t; module = t
        } else { throw ToolProblem("当前语言没有可用的本地语音模型。") }
        return (transcriber,fallback,module)
    }
    static func availability(locale:Locale,dictation:Bool) async -> String {
        do {
            let (_,fallback,module) = try await modules(locale:locale,dictation:dictation)
            let mode = fallback == nil ? "标准" : "听写"
            switch await AssetInventory.status(forModules:[module]) {
            case .installed: return mode+"模型已就绪"
            case .downloading: return mode+"模型下载中"
            case .supported: return mode+"模型首次使用需下载"
            default: return "该语言暂无可用模型"
            }
        } catch { return error.localizedDescription }
    }
    static func open(locale:Locale,dictation:Bool,callback:@escaping Callback) async throws -> AppleTranscription {
        let (transcriber,fallback,module) = try await modules(locale:locale,dictation:dictation)
        if let request = try await AssetInventory.assetInstallationRequest(supporting:[module]) {
            let confirm = await MainActor.run { toolConfirm("下载系统语音模型？","首次使用此语言需要 Apple 提供的语音资源。音频仅在本机处理。取消后可先保存录音。","下载") }
            guard confirm else { throw ToolProblem("尚未安装语音模型，可稍后重新转写。") }
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard let fmt = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]) else { throw ToolProblem("本地语音模型无法初始化。") }
        let engine = AppleTranscription(module:module,format:fmt)
        try await engine.analyzer.prepareToAnalyze(in:fmt)
        engine.listener = Task {
            func receive(_ range: CMTimeRange,_ text:AttributedString,_ final:Bool) {
                let s = String(text.characters).trimmingCharacters(in:.whitespacesAndNewlines)
                guard !s.isEmpty,range.start.seconds.isFinite,range.end.seconds.isFinite else { return }
                callback(TranscriptLine(time:range.start.seconds,end:range.end.seconds,text:s),final)
            }
            if let transcriber {
                for try await r in transcriber.results { receive(r.range,r.text,r.isFinal) }
            } else if let fallback {
                for try await r in fallback.results { receive(r.range,r.text,r.isFinal) }
            }
        }
        do { try await engine.analyzer.start(inputSequence:engine.stream) }
        catch { engine.cancel(); throw error }
        return engine
    }
    func push(_ chunk: AVAudioPCMBuffer) throws {
        let buffer = try convert.convert(chunk,to:format)
        if buffer.frameLength > 0 {
            switch source.yield(AnalyzerInput(buffer:buffer)) {
            case .enqueued: break
            default: throw ToolProblem("识别暂时跟不上录音，保存后可重新转写。")
            }
        }
    }
    func finish() async throws {
        source.finish()
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await listener?.value
        } catch { cancel(); throw error }
    }
    func cancel() {
        source.finish(); listener?.cancel()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}

enum VoiceAudio {
    static let rate = 16000
    static let format = AVAudioFormat(standardFormatWithSampleRate:Double(rate),channels:1)!
    static func makeFile(_ url:URL) throws -> AVAudioFile {
        try AVAudioFile(forWriting:url,settings:[
            AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:Double(rate), AVNumberOfChannelsKey:1,
            AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false,AVLinearPCMIsBigEndianKey:false,AVLinearPCMIsNonInterleaved:false
        ])
    }
    static func pcm(_ sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        guard let desc = CMSampleBufferGetFormatDescription(sample) else { throw ToolProblem("未找到音频参数。") }
        let format = AVAudioFormat(cmAudioFormatDescription:desc)
        guard let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(sample.numSamples)) else { throw ToolProblem("音轨格式不可用。") }
        buffer.frameLength = buffer.frameCapacity
        let err = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample,at:0,frameCount:Int32(sample.numSamples),into:buffer.mutableAudioBufferList)
        guard err == noErr else { throw ToolProblem("未能读取音频采样。") }
        return buffer
    }
    static func importFile(_ source: URL,to url: URL) async throws -> Double {
        let asset = AVURLAsset(url:source)
        let tracks = try await asset.loadTracks(withMediaType:.audio)
        guard !tracks.isEmpty else { throw ToolProblem("文件中没有可用的音轨。") }
        let reader = try AVAssetReader(asset:asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks:tracks,audioSettings:[
            AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:Double(rate),AVNumberOfChannelsKey:1,
            AVLinearPCMIsFloatKey:true,AVLinearPCMBitDepthKey:32,AVLinearPCMIsNonInterleaved:true,AVLinearPCMIsBigEndianKey:false
        ])
        guard reader.canAdd(output) else { throw ToolProblem("该音轨无法解码。") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ToolProblem("无法读取音轨。") }
        let target = try makeFile(url)
        let converter = VoiceResampler()
        // 写入过程中 AVAudioFile.length 可能只统计已落盘的整块，用实际写入帧数计算时长。
        var written: Int64 = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try autoreleasepool {
                let buf = try converter.convert(pcm(sample),to:format)
                if buf.frameLength > 0 { try target.write(from:buf); written += Int64(buf.frameLength) }
            }
        }
        guard reader.status == .completed,written > 0 else { throw reader.error ?? ToolProblem("音轨为空或文件不完整。") }
        return Double(written)/Double(rate)
    }
    static func peaks(_ url:URL) throws -> [Float] {
        let file = try AVAudioFile(forReading:url)
        guard file.length > 0,let buf = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:8192) else { return [] }
        var result = [Float](repeating:0,count:360)
        let step = max(1,Double(file.length)/360)
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let position = file.framePosition
            try file.read(into:buf)
            guard let samples = buf.floatChannelData?[0], buf.frameLength > 0 else { break }
            for i in stride(from:0,to:Int(buf.frameLength),by:8) {
                let n = min(359,Int(Double(position+Int64(i))/step))
                result[n] = max(result[n],abs(samples[i]))
            }
        }
        return result
    }
    static func transcribe(_ url:URL,using recognizer:LocalTranscription,progress: @Sendable (Double)->Void) async throws {
        let file = try AVAudioFile(forReading:url)
        var last = -1
        while file.framePosition < file.length {
            try Task.checkCancellation()
            guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:16000) else { throw ToolProblem("可用内存不足。") }
            try file.read(into:buffer)
            if buffer.frameLength == 0 { break }
            try recognizer.push(buffer)
            let pct = Int(file.framePosition*100/file.length)
            if pct != last { last = pct; progress(Double(pct)/100) }
            // 给本机推理队列留出消费时间，避免长录音无限制堆积。
            try await Task.sleep(for:.milliseconds(32))
        }
        try await recognizer.finish()
    }
}

struct VoiceInput:Identifiable,Equatable,Sendable {
    let id:AudioDeviceID
    let name:String
    static let automatic = Self(id:0,name:"系统默认麦克风")

    static func available() -> [Self] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var key = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDevices,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var size:UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system,&key,0,nil,&size) == noErr,size > 0 else { return [automatic] }
        var ids = [AudioDeviceID](repeating:0,count:Int(size)/MemoryLayout<AudioDeviceID>.stride)
        guard AudioObjectGetPropertyData(system,&key,0,nil,&size,&ids) == noErr else { return [automatic] }
        var list = [Self]()
        var streams = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreams,mScope:kAudioObjectPropertyScopeInput,mElement:kAudioObjectPropertyElementMain)
        var label = AudioObjectPropertyAddress(mSelector:kAudioObjectPropertyName,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var primary = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultInputDevice,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var current:AudioDeviceID = 0
        size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(system,&primary,0,nil,&size,&current)
        for id in ids {
            guard AudioObjectGetPropertyDataSize(id,&streams,0,nil,&size) == noErr,size > 0 else { continue }
            var value:Unmanaged<CFString>?
            size = UInt32(MemoryLayout.size(ofValue:value))
            guard AudioObjectGetPropertyData(id,&label,0,nil,&size,&value) == noErr,let value else { continue }
            list.append(Self(id:id,name:value.takeRetainedValue() as String))
        }
        let title = list.first { $0.id == current }.map { "系统默认 · "+$0.name } ?? automatic.name
        return [Self(id:0,name:title)]+list
    }
}

final class VoiceCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label:"friday.record.audio",qos:.userInitiated)
    private var engine:AVAudioEngine?
    private var inputToken:UUID?
    private var stream: SCStream?
    private let micConvert = VoiceResampler(), systemConvert = VoiceResampler()
    private var mic = [Float](), system = [Float]()
    private var written: Int64 = 0
    private var timer: DispatchSourceTimer?
    private var file: AVAudioFile?
    private var speech: LocalTranscription?
    private var started = false,paused = false, systemOn = false
    var meter: @Sendable (Double,Float) -> Void = { _,_ in }
    var issue: @Sendable (String,Bool) -> Void = { _,_ in }
    // 只更换当前录音引擎的输入，连接成功后才交接，失败继续使用原麦克风。
    func selectInput(_ device:VoiceInput) throws {
        let next = AVAudioEngine()
        let input = next.inputNode
        if device.id != 0 {
            guard let unit = input.audioUnit else { throw ToolProblem("无法连接所选麦克风。") }
            var identifier = device.id
            guard AudioUnitSetProperty(unit,kAudioOutputUnitProperty_CurrentDevice,kAudioUnitScope_Global,0,
                                       &identifier,UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else {
                throw ToolProblem("麦克风不可用，请选择其他设备。")
            }
        }
        let fmt = input.outputFormat(forBus:0)
        guard fmt.channelCount > 0,fmt.sampleRate > 0 else { throw ToolProblem("没有可用的麦克风。") }
        let token = UUID()
        input.installTap(onBus:0,bufferSize:2048,format:fmt) { [weak self] buffer,_ in
            guard let self,let owned = buffer.copy() as? AVAudioPCMBuffer else { return }
            self.queue.async {
                guard self.inputToken == token else { return }
                self.receive(owned,microphone:true)
            }
        }
        next.prepare()
        do { try next.start() } catch { input.removeTap(onBus:0);throw error }
        queue.sync { inputToken = token }
        engine?.inputNode.removeTap(onBus:0)
        engine?.stop()
        engine = next
    }
    func begin(_ url:URL,microphone:Bool,desktop:Bool,recognizer:LocalTranscription?,device:VoiceInput = .automatic) async throws {
        if microphone, !(await Self.allowed()) { throw ToolProblem("请在系统设置的「隐私与安全性 → 麦克风」中允许录音。") }
        file = try VoiceAudio.makeFile(url)
        speech = recognizer
        if desktop { try await toggleSystem(true) }
        if microphone { try selectInput(device) }
        queue.sync {
            started = true
            let clock = DispatchSource.makeTimerSource(queue:queue)
            clock.schedule(deadline:.now()+0.16,repeating:0.08,leeway:.milliseconds(5))
            clock.setEventHandler { [weak self] in self?.mix() }
            timer = clock; clock.resume()
        }
    }
    static func allowed() async -> Bool { await AVCaptureDevice.requestAccess(for:.audio) }
    func toggleSystem(_ on:Bool) async throws {
        if !on {
            if let stream { try await stream.stopCapture() }
            stream = nil
            queue.sync { systemOn = false;system.removeAll() }
            return
        }
        let available = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
        guard let display = available.displays.first else { throw ToolProblem("无法获取系统声音，请检查屏幕与系统音频录制权限。") }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.width = 2; config.height = 2
        config.minimumFrameInterval = CMTime(value:1,timescale:1)
        config.sampleRate = VoiceAudio.rate; config.channelCount = 1
        let filter = SCContentFilter(display:display,excludingWindows:[])
        let capture = SCStream(filter:filter,configuration:config,delegate:self)
        try capture.addStreamOutput(self,type:.audio,sampleHandlerQueue:queue)
        try await capture.startCapture()
        stream = capture
        queue.sync { systemOn = true }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if self.started && self.systemOn { self.issue(error.localizedDescription,true) } }
    }
    func stream(_ stream:SCStream,didOutputSampleBuffer sampleBuffer:CMSampleBuffer,of type:SCStreamOutputType) {
        guard type == .audio,started,systemOn,!paused,sampleBuffer.isValid else { return }
        do { receive(try VoiceAudio.pcm(sampleBuffer),microphone:false) }
        catch { issue(error.localizedDescription,true) }
    }
    private func receive(_ input:AVAudioPCMBuffer,microphone:Bool) {
        guard started,!paused else { return }
        do {
            let buffer = try (microphone ? micConvert : systemConvert).convert(input,to:VoiceAudio.format)
            guard let data = buffer.floatChannelData?[0] else { return }
            let samples = UnsafeBufferPointer(start:data,count:Int(buffer.frameLength))
            if microphone { mic.append(contentsOf:samples) } else { system.append(contentsOf:samples) }
        } catch { issue(error.localizedDescription,true) }
    }
    // 两路在同一条队列、同一采样时钟下混音。短暂静音补零，不能把两路音频首尾拼接。
    private func mix(flushing: Bool = false) {
        guard started,!paused,let file else { return }
        let count = flushing ? max(mic.count,system.count) : max(1280,max(mic.count,system.count)-3200)
        guard count > 0, let pcm = AVAudioPCMBuffer(pcmFormat:VoiceAudio.format,frameCapacity:AVAudioFrameCount(count)),
              let out = pcm.floatChannelData?[0] else { return }
        pcm.frameLength = AVAudioFrameCount(count)
        var peak:Float = 0
        for i in 0..<count {
            let sample = (i < mic.count ? mic[i] : 0) + (i < system.count ? system[i] : 0)
            out[i] = min(1,max(-1,sample)); peak = max(peak,abs(out[i]))
        }
        mic.removeFirst(min(count,mic.count));system.removeFirst(min(count,system.count))
        do { try file.write(from:pcm) }
        catch { paused = true;issue(error.localizedDescription,true);return }
        do { try speech?.push(pcm) }
        catch { speech?.cancel();speech = nil;issue(error.localizedDescription,false) }
        written += Int64(count)
        meter(Double(written)/Double(VoiceAudio.rate),peak)
    }
    func pause(_ value:Bool) { queue.sync { if value { mix(flushing:true) }; paused = value } }
    func stop() async throws -> LocalTranscription? {
        let recognizer = queue.sync {
            timer?.cancel();timer = nil
            mix(flushing:true);started = false;file = nil
            return speech
        }
        engine?.inputNode.removeTap(onBus:0);engine?.stop();engine = nil
        if let stream { try await stream.stopCapture() }
        stream = nil
        return recognizer
    }
}
