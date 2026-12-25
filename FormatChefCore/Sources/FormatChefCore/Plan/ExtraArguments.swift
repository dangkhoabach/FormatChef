import Foundation

/// Arguments for ffmpeg in somebody's own words, added to those FormatChef works out.
///
/// They may come with a preset file from anywhere, so they are read against lists of what is allowed: options of the
/// encoder and of the new file, and filters that only look at the picture or the sound. Nothing in them can name
/// another file to read or to write, and no shell sees them.
public struct ExtraArguments: Hashable, Sendable {
    public enum Problem: Error, Hashable, Sendable {
        /// A quotation mark that is never closed.
        case openQuote
        /// Something that stands where an option should: ffmpeg would write a file of that name.
        case notAnOption(String)
        case valueMissing(String)
        case optionNotAllowed(String)
        case filterNotAllowed(String)
    }

    /// As they go to ffmpeg, without the filters.
    public private(set) var options: [String] = []
    /// Added after the filters FormatChef uses itself, rather than in their place.
    public private(set) var videoFilters: [String] = []
    public private(set) var audioFilters: [String] = []
    /// Something of it only counts when the picture and the sound are encoded.
    public private(set) var needsEncoding = false

    /// None.
    public init() {}

    public init(_ text: String?) throws(Problem) {
        var words = try Self.words(text ?? "")[...]
        while let word = words.popFirst() {
            guard word.wholeMatch(of: /-[a-zA-Z][a-zA-Z0-9_-]*(:[a-zA-Z0-9_:.-]*)?/) != nil else { throw .notAnOption(word) }
            let parts = word.dropFirst().split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let name = parts[0], stream = parts.count > 1 ? parts[1] : ""
            guard Self.isAllowed(name) else { throw .optionNotAllowed(word) }
            if !Self.aboutTheFile.contains(name) { needsEncoding = true }
            if Self.switches.contains(name) {
                options.append(word)
                continue
            }
            guard let value = words.popFirst() else { throw .valueMissing(word) }
            switch name {
            case "vf": videoFilters.append(try Self.checked(value))
            case "af": audioFilters.append(try Self.checked(value))
            case "filter":
                switch stream.first {
                case "v": videoFilters.append(try Self.checked(value))
                case "a": audioFilters.append(try Self.checked(value))
                default: throw .optionNotAllowed(word)
                }
            default: options += [word, value]
            }
        }
    }

    /// Splits the text as a shell would: at spaces, except inside quotation marks and after a backslash.
    static func words(_ text: String) throws(Problem) -> [String] {
        var words: [String] = [], word: String?, quote: Character?
        var rest = Substring(text)
        while let character = rest.popFirst() {
            if let open = quote {
                if character == open { quote = nil } else if character == "\\", open == "\"", let next = rest.first, "\"\\".contains(next) { word?.append(rest.removeFirst()) } else { word?.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                word = word ?? ""
            } else if character == "\\", let next = rest.popFirst() {
                word = (word ?? "") + String(next)
            } else if character.isWhitespace {
                if let done = word { words.append(done) }
                word = nil
            } else {
                word = (word ?? "") + String(character)
            }
        }
        guard quote == nil else { throw .openQuote }
        return words + (word.map { [$0] } ?? [])
    }

    // MARK: - Options

    /// ffmpeg's own options, as of 9.1, apart from those of the encoders and containers: only the ones listed here as
    /// allowed get through. The rest read or write files, choose streams, or are what FormatChef decides itself.
    private static let ffmpegsOwn = set("""
        f y n ignore_unknown copy_unknown recast_media pre map t to fs ss sseof seek_timestamp accurate_seek isync itsoffset itsscale timestamp \
        keep_metadata program stream_group dframes benchmark benchmark_all progress stdin timelimit dump hex re readrate readrate_initial_burst \
        readrate_catchup target frame_drop_threshold copyts start_at_zero copytb shortest_buf_duration dts_delta_threshold dts_error_threshold xerror \
        abort_on copypriorss frames filter_threads filter_buffered_frames reinit_filter drop_changed filter_complex filter_complex_threads lavfi \
        filter_complex_script filter_script print_graphs print_graphs_file print_graphs_format auto_conversion_filters stats stats_period attach dump_attachment \
        stream_loop debug_ts max_error_rate discard thread_queue_size find_stream_info stats_enc_pre stats_enc_post stats_mux_pre stats_enc_pre_fmt \
        stats_enc_post_fmt stats_mux_pre_fmt reinit_opts vframes display_rotation display_hflip display_vflip mastering_display content_light vn pass \
        passlogfile vstats vstats_file vstats_version streamid hwaccel hwaccel_device hwaccel_output_format hwaccels autorotate autoscale \
        apply_cropping fix_sub_duration_heartbeat aframes guess_layout_max fix_sub_duration canvas_size sdp_file apre vpre spre fpre \
        muxing_queue_data_threshold dcodec vaapi_device qsv_device init_hw_device filter_hw_device sources sinks L license h help version buildconf \
        formats muxers demuxers devices codecs decoders encoders bsfs protocols filters pix_fmts layouts sample_fmts dispositions colors loglevel v \
        report max_alloc cpuflags cpucount hide_banner i protocol_whitelist protocol_blacklist format_whitelist codec_whitelist dump_separator
        """)

    /// Of ffmpeg's own, those that stand alone.
    private static let switches = set("an sn dn bitexact shortest copyinkf force_fps")

    /// What changes nothing in the picture or the sound: a film may still go in as it is.
    private static let aboutTheFile = set("""
        metadata map_metadata map_chapters disposition movflags tag vtag atag stag timecode bitexact an sn dn muxdelay muxpreload max_muxing_queue_size
        """)

    private static func isAllowed(_ name: String) -> Bool {
        // `-noxerror` is how ffmpeg writes "not `-xerror`"; it takes no value either.
        !ffmpegsOwn.contains(name) && !(name.hasPrefix("no") && (ffmpegsOwn.contains(String(name.dropFirst(2))) || switches.contains(String(name.dropFirst(2)))))
    }

    // MARK: - Filters

    /// One picture or sound in, one out, and no option that names a file. A test asks the bundled ffmpeg about each of them.
    static let filters = set("""
        atadenoise avgblur backgroundkey bbox bilateral bitplanenoise blackdetect bwdif cas chromahold chromakey chromanr chromashift colorbalance \
        colorchannelmixer colorcontrast colorcorrect colorhold colorize colorkey colorlevels colorspace colortemperature convolution copy crop dblur \
        dctdnoiz deband deblock dedot deflate deflicker dejudder despill detelecine dilation doubleweave drawbox drawgrid edgedetect elbg epx erosion \
        estdif exposure fade fftdnoiz fftfilt field fieldorder fillborders format fps framerate framestep gblur geq gradfun grayworld greyedge hflip \
        hqx hsvhold hsvkey hue huesaturation idet il inflate kirsch lagfun lenscorrection limiter lumakey lut lutrgb lutyuv \
        median mestimate minterpolate monochrome negate nlmeans noformat noise normalize null pad photosensitivity pixelize prewitt pseudocolor random \
        removegrain rgbashift roberts rotate scale scharr scroll separatefields setdar setfield setparams setpts setrange setsar shear shufflepixels \
        shuffleplanes sobel swaprect swapuv tblend telecine thumbnail tile tiltandshift tmedian tmidequalizer tmix \
        tonemap transpose trim unsharp untile v360 vflip vibrance vignette weave xbr yadif yaepblur zoompan split \
        acompressor acontrast acopy acrusher adeclick adeclip adecorrelate adelay adenorm aderivative adrc adynamicequalizer adynamicsmooth aecho \
        aemphasis aeval aexciter afade afftdn afftfilt aformat afreqshift afwtdn agate aintegral alimiter allpass anlmdn anull apad aphaser aphaseshift \
        apsyclip apulsator aresample asetnsamples asetpts asetrate asoftclip asubboost asubcut asupercut asuperpass asuperstop atempo atilt atrim \
        bandpass bandreject bass biquad channelmap chorus compand compensationdelay crossfeed crystalizer dcshift deesser dialoguenhance dynaudnorm \
        earwax equalizer extrastereo flanger haas hdcd highpass highshelf lowpass lowshelf mcompand pan silenceremove speechnorm stereotools \
        stereowiden superequalizer surround tiltshelf treble tremolo vibrato virtualbass volume asplit amix overlay blend maskedmerge hstack vstack
        """)

    /// Reads the names of the filters the way ffmpeg does, and gives the text back when all of them are known.
    private static func checked(_ graph: String) throws(Problem) -> String {
        var rest = Substring(graph)
        repeat {
            skipLabels(&rest)
            let name = token(&rest, until: "=,;[").trimmingCharacters(in: .whitespacesAndNewlines)
            // A name may carry one of its own: "scale@big".
            guard filters.contains(String(name.prefix { $0 != "@" })) else { throw .filterNotAllowed(name.isEmpty ? graph : name) }
            if rest.first == "=" {
                rest.removeFirst()
                // "hue=/h=file" has ffmpeg read the value of h from that file.
                if token(&rest, until: "[],;").contains(/(^|:)\s*\//) { throw .filterNotAllowed("\(name)=/") }
            }
            skipLabels(&rest)
            guard let separator = rest.popFirst() else { return graph }
            guard separator == "," || separator == ";" else { throw .filterNotAllowed(graph) }
        } while true
    }

    private static func skipLabels(_ rest: inout Substring) {
        rest = rest.drop(while: \.isWhitespace)
        while rest.first == "[", let end = rest.firstIndex(of: "]") { rest = rest[rest.index(after: end)...].drop(while: \.isWhitespace) }
    }

    /// Up to one of those characters, unless it stands in single quotation marks or after a backslash.
    private static func token(_ rest: inout Substring, until ends: String) -> String {
        var token = ""
        while let character = rest.first, !ends.contains(character) {
            rest.removeFirst()
            if character == "\\", let next = rest.popFirst() {
                token.append(next)
            } else if character == "'" {
                while let next = rest.popFirst(), next != "'" { token.append(next) }
            } else {
                token.append(character)
            }
        }
        return token
    }

    private static func set(_ words: String) -> Set<String> { Set(words.split(whereSeparator: \.isWhitespace).map(String.init)) }
}
