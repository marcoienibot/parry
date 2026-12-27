// SPDX-License-Identifier: GPL-3.0-or-later
// A stand-alone pipe filter. The caller sets its working directory to the model folder.
// Input: "speaker rate-in-hundredths language utf8-size\n" then exactly that many bytes.
// Output: little-endian uint32 byte count, or zero on failure, followed by a mono PCM WAV and,
// for each spoken word, two int32: its first sample and its number of sounds.
#include "c-api.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static float voice[24000 * 90];
static int32_t size, spoken, words[24000 * 90 / 600][2];

// Shorten a pause to 60%. sherpa-onnx could, but wouldn't tell where the words are afterwards.
static void shorten(int32_t pause) {
    size -= pause - (int32_t)(pause * 0.6f);
    for (int32_t i = spoken; i > 0 && words[i - 1][0] > size; i--) words[i - 1][0] = size;
}

static int32_t add_chunk(const float *audio, int32_t n, float progress, void *arg) {
    (void)progress, (void)arg;
    // scripts/add-word-timing.py makes the model end with the length of each token
    // in 25 ms steps, the tokens and their number.
    int32_t tokens = n > 0 && audio[n - 1] >= 1 && audio[n - 1] * 2 < n ? (int32_t)audio[n - 1] : 0;
    const float *ids = audio + n - 1 - tokens, *lengths = ids - tokens;
    int32_t samples = 0;
    for (int32_t i = 0; i < tokens; i++) samples += (int32_t)lengths[i] * 600;
    if (samples + 2 * tokens + 1 == n) n = samples;
    else tokens = 0;
    int32_t token = 0, next = 0, pause = 0;
    int inside = 0;
    for (int32_t i = 0; i < n; i++) {
        for (; token < tokens && i == next; next += (int32_t)lengths[token++] * 600) {
            // In tokens.txt, 0 is padding, 1 to 15 are punctuation, 16 is a space and 156 to 158
            // are marks for stress and length.
            const int32_t id = (int32_t)ids[token];
            if (id == 0 || id == 16) {
                inside = 0;
            } else if (id > 16) {
                if (!inside) words[spoken++][0] = size;
                inside = 1;
                words[spoken - 1][1] += id < 156 || id > 158;
            }
        }
        const int quiet = fabsf(audio[i]) <= 0.01f;
        if (!quiet && pause >= 4800) shorten(pause);
        pause = quiet ? pause + 1 : 0;
        if (size == (int32_t)(sizeof voice / sizeof *voice)) {
            size = 0;
            return 0;
        }
        voice[size++] = audio[i];
    }
    if (pause > 4800) shorten(pause);
    return 1;
}

static int write_audio(void) {
    uint32_t bytes = 0;
    char *wave = NULL;
    if (size > 0) {
        // Keep 50 ms of the silence before the voice, so speech starts sooner.
        // SpeechTiming finds the voice with the same threshold.
        int32_t start = 0;
        while (start < size && fabsf(voice[start]) * 32767 < 328) start++;
        start = start > 1200 ? start - 1200 : 0;
        for (int32_t i = 0; i < spoken; i++) words[i][0] -= start;
        const size_t audio = (size_t)SherpaOnnxWaveFileSize(size - start), timing = (size_t)spoken * sizeof *words;
        bytes = (uint32_t)(audio + timing);
        wave = malloc(bytes);
        if (!wave) return 0;
        SherpaOnnxWriteWaveToBuffer(voice + start, size - start, 24000, wave);
        memcpy(wave + audio, words, timing);
    }
    int ok = fwrite(&bytes, sizeof(bytes), 1, stdout) == 1 &&
             (!bytes || fwrite(wave, 1, bytes, stdout) == bytes) && fflush(stdout) == 0;
    free(wave);
    memset(words, 0, (size_t)spoken * sizeof *words);
    size = spoken = 0;
    return ok;
}

int main(int argc, char **argv) {
    if (argc > 2 || (argc == 2 && strcmp(argv[1], "--compact") != 0)) return 1;
    alarm(30);
    const int compact = argc == 2;
    SherpaOnnxOfflineTtsConfig config = {0};
    config.model.kokoro.model = compact ? "model.int8.onnx" : "model.ort";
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
        request.silence_scale = 1;
        request.extra = extra;
        const SherpaOnnxGeneratedAudio *audio =
            SherpaOnnxOfflineTtsGenerateWithConfig(tts, text, &request, add_chunk, NULL);
        int ok = write_audio();
        if (audio) SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
        if (!ok) break;
        alarm(0);
    }
    SherpaOnnxDestroyOfflineTts(tts);
    return 0;
}
