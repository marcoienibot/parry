// SPDX-License-Identifier: GPL-3.0-or-later
// A stand-alone pipe filter. The caller sets its working directory to the model folder.
// Input: "speaker rate-in-hundredths language utf8-size\n" then exactly that many bytes.
// Output: little-endian uint32 byte count followed by a mono PCM WAV, or zero on failure.
#include "c-api.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Decibels that bring each speaker to about -19 LUFS. Their own levels range from -30 to -18.
static const signed char gains[54] = {
    6, 2, 5, 7, 7, 3, 6, 11, 6, 5, 8, 3, 6, 5, 4, 6, 8, 7,
    3, 7, 5, 5, 2, 6, 6, 7, 6, 8, 8, 7, 3, 0, 1, 0, 2, -1,
    4, 0, 0, 0, 0, 0, 8, 7, 7, 5, 3, 1, 3, 5, 6, 5, 8, 7
};

static void level(float *samples, int count, int speaker) {
    float gain = speaker < 54 ? powf(10, gains[speaker] / 20.0f) : 1;
    for (int i = 0; i < count; i++) {
        float value = samples[i] * gain, size = fabsf(value);
        // Round off the few peaks above 70% instead of clipping them.
        samples[i] = size > 0.7f ? copysignf(1 - 0.09f / (size - 0.4f), value) : value;
    }
}

static int write_audio(const SherpaOnnxGeneratedAudio *audio, int speaker) {
    uint32_t size = 0;
    char *wave = NULL;
    if (audio && audio->n > 0 && audio->n <= 24000 * 90) {
        level((float *)audio->samples, audio->n, speaker);
        size = (uint32_t)SherpaOnnxWaveFileSize(audio->n);
        wave = malloc(size);
        if (!wave) return 0;
        SherpaOnnxWriteWaveToBuffer(audio->samples, audio->n, audio->sample_rate, wave);
    }
    int ok = fwrite(&size, sizeof(size), 1, stdout) == 1 &&
             (!size || fwrite(wave, 1, size, stdout) == size) && fflush(stdout) == 0;
    free(wave);
    return ok;
}

int main(int argc, char **argv) {
    if (argc > 2 || (argc == 2 && strcmp(argv[1], "--compact") != 0)) return 1;
    alarm(30);
    const int compact = argc == 2;
    SherpaOnnxOfflineTtsConfig config = {0};
    config.model.kokoro.model = compact ? "model.int8.onnx" : "model.onnx";
    config.model.kokoro.voices = "voices.bin";
    config.model.kokoro.tokens = "tokens.txt";
    config.model.kokoro.data_dir = "espeak-ng-data";
    config.model.kokoro.lexicon = "lexicon-zh.txt";
    config.model.kokoro.lang = "en-us";
    config.model.num_threads = compact ? 2 : 4;
    // ONNX Runtime settings. sherpa-onnx exits if the file is missing.
    config.model.provider = compact ? "cpu:model.int8.cfg" : "cpu:model.cfg";
    config.max_num_sentences = 1;
    const SherpaOnnxOfflineTts *tts = SherpaOnnxCreateOfflineTts(&config);
    if (!tts) return 1;

    char header[64], text[4097], language[10], extra[32];
    int speaker, speed, count;
    alarm(0);
    while (fgets(header, sizeof header, stdin)) {
        alarm(30);
        if (sscanf(header, "%d %d %9[a-z-] %d", &speaker, &speed, language, &count) != 4 ||
            speaker < 0 || speaker >= SherpaOnnxOfflineTtsNumSpeakers(tts) ||
            speed < 60 || speed > 160 || count <= 0 || count >= (int)sizeof text ||
            fread(text, 1, count, stdin) != (size_t)count) break;
        text[count] = 0;
        snprintf(extra, sizeof extra, "{\"lang\":\"%s\"}", language);
        SherpaOnnxGenerationConfig request = {0};
        request.sid = speaker;
        request.speed = (float)speed / 100;
        request.silence_scale = 0.6f;
        request.extra = extra;
        const SherpaOnnxGeneratedAudio *audio =
            SherpaOnnxOfflineTtsGenerateWithConfig(tts, text, &request, NULL, NULL);
        int ok = write_audio(audio, speaker);
        if (audio) SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
        if (!ok) break;
        alarm(0);
    }
    SherpaOnnxDestroyOfflineTts(tts);
    return 0;
}
