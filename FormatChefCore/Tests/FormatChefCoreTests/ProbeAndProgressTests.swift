import Foundation
import Testing
@testable import FormatChefCore

struct ProbeTests {
    func parse(_ json: String, _ fileExtension: String = "mov") throws -> MediaInfo { try ProbeParser.parse(Data(json.utf8), fileExtension: fileExtension) }

    @Test func aPortraitPhoneVideo() throws {
        let info = try parse(#"""
        {"streams":[
          {"index":0,"codec_name":"hevc","codec_type":"video","width":1920,"height":1080,"pix_fmt":"yuv420p10le","r_frame_rate":"60/1","avg_frame_rate":"36000/1201","color_transfer":"arib-std-b67","color_range":"tv","field_order":"progressive","bits_per_raw_sample":"10","disposition":{"attached_pic":0},"side_data_list":[{"side_data_type":"DOVI configuration record"},{"side_data_type":"Display Matrix","rotation":-90}]},
          {"index":1,"codec_name":"aac","codec_type":"audio","sample_rate":"44100","channels":2,"bit_rate":"128000","tags":{"language":"und"}},
          {"index":2,"codec_type":"data","codec_tag_string":"mebx"}],
         "format":{"format_name":"mov,mp4,m4a,3gp,3g2,mj2","duration":"12.5","size":"1000","start_time":"0.000000"}}
        """#)
        let video = try #require(info.video)
        #expect(video.size == PixelSize(1080, 1920) && video.rotation == 90 && video.isHDR && video.bitDepth == 10)
        #expect(abs(video.frameRate - 29.975) < 0.01 && video.colorRange == "tv")
        #expect(info.kind == .video && info.duration == 12.5 && info.formatName == "MOV")
        #expect(info.audio == [AudioStream(index: 1, codec: "aac", sampleRate: 44_100, bitRate: 128_000)])
    }

    @Test func aSongWithACoverIsSound() throws {
        let info = try parse(#"""
        {"streams":[{"index":0,"codec_name":"mp3","codec_type":"audio","channels":2},
          {"index":1,"codec_name":"mjpeg","codec_type":"video","width":500,"height":500,"disposition":{"attached_pic":1}}],
         "format":{"format_name":"mp3","duration":"200"}}
        """#, "mp3")
        #expect(info.kind == .audio && info.video == nil && info.coverIndex == 1)
    }

    @Test func oldDVDPixelsAreMadeSquare() throws {
        let info = try parse(#"{"streams":[{"index":0,"codec_name":"mpeg2video","codec_type":"video","width":720,"height":576,"sample_aspect_ratio":"64:45","field_order":"tt","avg_frame_rate":"25/1"}],"format":{"format_name":"mpeg"}}"#, "vob")
        #expect(info.video?.size == PixelSize(1024, 576) && info.video?.isInterlaced == true && info.video?.hasSquarePixels == false)
        #expect(info.duration == nil)
    }

    @Test(arguments: ["", "not json", "{}", #"{"streams":[]}"#, #"{"streams":[{"codec_type":"video"}],"format":{}}"#, #"{"streams":[{"codec_type":"subtitle","codec_name":"subrip"}]}"#])
    func whatHasNoPictureOrSoundIsUnreadable(json: String) {
        #expect(throws: ConversionFailure.unreadable) { try self.parse(json) }
    }

    @Test func missingFieldsAreFilledIn() throws {
        let info = try parse(#"{"streams":[{"codec_type":"video","codec_name":"h264","width":100,"height":50,"avg_frame_rate":"0/0","r_frame_rate":"90000/1"}]}"#)
        #expect(info.video?.frameRate == 30 && info.video?.bitDepth == 8)
    }
}

struct ProgressParserTests {
    /// What ffmpeg 9.1 printed, shortened.
    let output = """
    frame=0
    fps=0.00
    bitrate=N/A
    total_size=0
    out_time_us=N/A
    out_time_ms=N/A
    out_time=N/A
    speed=N/A
    progress=continue
    frame=60
    total_size=250000
    out_time_us=1988000
    out_time_ms=1988000
    speed=6.62x
    progress=continue
    frame=300
    total_size=1300000
    out_time_us=9990000
    speed=   7x
    progress=end
    """

    @Test func progressGrowsToTheEnd() {
        var parser = ProgressParser()
        let reports = output.split(separator: "\n").compactMap { parser.add(String($0)) }
        #expect(reports.map(\.time) == [1.988, 9.99] && reports.map(\.bytes) == [250_000, 1_300_000])
        #expect(reports.map(\.speed) == [6.62, 7] && reports.map(\.isLast) == [false, true])
        var pace = Pace()
        let progress = zip(reports, [0, 1]).map { ConversionProgress($0, duration: 10, pace: &pace, now: $1) }
        #expect(progress[0].fraction == 0.1988 && progress[1].fraction == 1 && progress[1].secondsLeft == 0)
        #expect(progress[0].expectedBytes == 1_257_545)
    }

    @Test func aBlockCutInTheMiddleGivesNothing() {
        var parser = ProgressParser()
        #expect(parser.add("out_time_us=5") == nil && parser.add("garbage") == nil)
        #expect(parser.add("progress=continue") != nil)
        // Nothing of the block before is left over.
        #expect(parser.add("progress=continue") == nil)
    }

    @Test func aFileOfUnknownLengthHasNoPercentage() {
        var pace = Pace()
        let progress = ConversionProgress(ProgressParser.Report(time: 5, bytes: 100, speed: 2, isLast: false), duration: nil, pace: &pace, now: 0)
        #expect(progress.fraction == 0 && progress.secondsLeft == nil && progress.expectedBytes == nil)
    }

    @Test func thePictureCountsNotTheSoundAheadOfIt() {
        var pace = Pace()
        let report = ProgressParser.Report(time: 4, frames: 60, bytes: 100, speed: 2, isLast: false)
        #expect(ConversionProgress(report, duration: 10, frameRate: 30, pace: &pace, now: 0).fraction == 0.2)
    }

    @Test func theTimeLeftFollowsTheRecentSpeed() {
        var pace = Pace()
        for second in 0...5 { pace.add(Double(second) * 10 + 1, at: Double(second)) }
        #expect(pace.speed == 10)
        for second in 6...40 { pace.add(51 + Double(second - 5) * 2, at: Double(second)) }
        #expect(pace.speed == 2)
        // A minute's pause doesn't count.
        pace.add(123, at: 100)
        #expect(pace.speed == nil)
        pace.add(126, at: 101)
        #expect(pace.speed == 3)
    }
}
