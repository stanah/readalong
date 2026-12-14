// One context per session, one JSON request/reply per line on inherited pipes.
// The parent launches this helper under sandbox-exec with network access denied.
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>
#include <algorithm>
#include <atomic>
#include <cstring>
#include <whisper.h>

// whisper.cpp may silently fall back to CPU. Observe backend selection, not
// the presence of a GPU or whether the library was compiled with Metal.
static std::atomic<bool> metal{false};
static void backendLog(enum ggml_log_level, const char *line, void *) {
    if (strstr(line, "using Metal") && strstr(line, "backend")) metal = true;
}

static NSDictionary *decode(whisper_context *context, const char *language, NSDictionary *request) {
    NSString *path = request[@"wav"];
    NSString *prompt = request[@"prompt"];
    if (![path isKindOfClass:NSString.class] || !path.isAbsolutePath ||
        ![prompt isKindOfClass:NSString.class]) return nil;

    AVAudioFile *file = [[AVAudioFile alloc] initForReading:[NSURL fileURLWithPath:path] error:nil];
    AVAudioFormat *format = file.processingFormat;
    if (format.sampleRate != WHISPER_SAMPLE_RATE || format.channelCount != 1 ||
        file.length <= 0 || file.length > WHISPER_SAMPLE_RATE * 31) return nil;
    AVAudioPCMBuffer *audio = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format
                                                          frameCapacity:(AVAudioFrameCount)file.length];
    if (!audio || ![file readIntoBuffer:audio error:nil] || !audio.floatChannelData ||
        !audio.frameLength) return nil;

    auto params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.language = language;
    params.initial_prompt = prompt.length ? prompt.UTF8String : nullptr;
    params.no_context = true; // Never carry text across tracks or clips.
    params.print_progress = params.print_realtime = params.print_timestamps = false;
    params.greedy.best_of = 1;
    params.temperature_inc = 0;
    params.n_threads = std::clamp((int)NSProcessInfo.processInfo.activeProcessorCount, 1, 6);
    if (!metal.load()) {
        // Whisper encodes 20 ms per position. Avoid processing all 30 seconds
        // on CPU for short clips. Leave one extra 128-position block of silence
        // (up to the model limit), with at least three blocks in total.
        const int positions = ((int)audio.frameLength + 319) / 320;
        const int blocks = std::max(3, (positions + 127) / 128 + 1);
        params.audio_ctx = std::min(whisper_model_n_audio_ctx(context), 128 * blocks);
    }
    if (whisper_full(context, params, audio.floatChannelData[0], (int)audio.frameLength)) return nil;

    NSMutableArray *parts = [NSMutableArray array];
    for (int i = 0; i < whisper_full_n_segments(context); ++i) {
        NSString *text = [NSString stringWithUTF8String:whisper_full_get_segment_text(context, i)];
        if (!text) return nil;
        [parts addObject:@{@"text": text, @"offsets": @{
            @"from": @(10 * whisper_full_get_segment_t0(context, i)),
            @"to": @(10 * whisper_full_get_segment_t1(context, i))
        }}];
    }
    return @{@"backend": metal.load() ? @"Metal" : @"CPU", @"transcription": parts};
}

int main(int argc, char **argv) {
    if (argc != 4) return 1;
    whisper_log_set(backendLog, nullptr);
    auto params = whisper_context_default_params();
    params.use_gpu = !strcmp(argv[3], "auto");
    whisper_context *context = whisper_init_from_file_with_params(argv[1], params);
    if (!context) return 2;
    int result = 0;
    char line[16384];
    while (fgets(line, sizeof(line), stdin)) {
        @autoreleasepool {
            NSData *data = [NSData dataWithBytes:line length:strlen(line)];
            id request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![request isKindOfClass:NSDictionary.class]) { result = 3; break; }
            NSDictionary *response = decode(context, argv[2], request);
            if (!response) { result = 4; break; }
            NSData *json = [NSJSONSerialization dataWithJSONObject:response options:0 error:nil];
            if (!json || fwrite(json.bytes, 1, json.length, stdout) != json.length ||
                fputc('\n', stdout) == EOF || fflush(stdout)) { result = 5; break; }
        }
    }
    whisper_free(context);
    return result;
}
