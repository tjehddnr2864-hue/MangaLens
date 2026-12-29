#include "CDetector.h"
#include <onnxruntime_c_api.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct MCDetector {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
};

static int failed(const OrtApi *api, OrtStatus *status, char *error, size_t size) {
    if (!status) return 0;
    snprintf(error, size, "%s", api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return 1;
}

MCDetector *mc_detector_create(const char *path, int threads, int low_memory, char *error, size_t size) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) {
        snprintf(error, size, "ONNX Runtime 버전이 맞지 않습니다.");
        return NULL;
    }
    MCDetector *d = calloc(1, sizeof *d);
    if (!d) return NULL;
    d->api = api;
    OrtSessionOptions *options = NULL;
    int bad = failed(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "manga", &d->env), error, size)
        || failed(api, api->CreateSessionOptions(&options), error, size)
        || failed(api, api->SetIntraOpNumThreads(options, threads), error, size)
        || failed(api, api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL), error, size)
        // 쪽 사이에 작업 메모리를 붙들고 있지 않게 한다. 조금 느려진다.
        || (low_memory && (failed(api, api->DisableCpuMemArena(options), error, size) || failed(api, api->DisableMemPattern(options), error, size)))
        || failed(api, api->CreateSession(d->env, path, options, &d->session), error, size)
        || failed(api, api->CreateCpuMemoryInfo(low_memory ? OrtDeviceAllocator : OrtArenaAllocator, OrtMemTypeDefault, &d->memory), error, size);
    if (options) api->ReleaseSessionOptions(options);
    if (bad) {
        mc_detector_free(d);
        return NULL;
    }
    return d;
}

void mc_detector_free(MCDetector *d) {
    if (!d) return;
    if (d->memory) d->api->ReleaseMemoryInfo(d->memory);
    if (d->session) d->api->ReleaseSession(d->session);
    if (d->env) d->api->ReleaseEnv(d->env);
    free(d);
}

int mc_detector_run(MCDetector *d, float *pixels, int64_t width, int64_t height,
                    int64_t *labels, float *boxes, float *scores, char *error, size_t size) {
    const OrtApi *api = d->api;
    const int64_t image_shape[] = {1, 3, MC_INPUT_SIDE, MC_INPUT_SIDE}, size_shape[] = {1, 2};
    int64_t original[] = {width, height};
    const char *input_names[] = {"images", "orig_target_sizes"}, *output_names[] = {"labels", "boxes", "scores"};
    OrtValue *inputs[2] = {NULL}, *outputs[3] = {NULL};
    int count = -1;

    if (!failed(api, api->CreateTensorWithDataAsOrtValue(d->memory, pixels, sizeof(float) * 3 * MC_INPUT_SIDE * MC_INPUT_SIDE,
                     image_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[0]), error, size)
        && !failed(api, api->CreateTensorWithDataAsOrtValue(d->memory, original, sizeof original,
                     size_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[1]), error, size)
        && !failed(api, api->Run(d->session, NULL, input_names, (const OrtValue *const *)inputs, 2, output_names, 3, outputs), error, size)) {
        OrtTensorTypeAndShapeInfo *info = NULL;
        size_t elements = 0;
        void *l, *b, *s;
        if (!failed(api, api->GetTensorTypeAndShape(outputs[2], &info), error, size)
            && !failed(api, api->GetTensorShapeElementCount(info, &elements), error, size)
            && !failed(api, api->GetTensorMutableData(outputs[0], &l), error, size)
            && !failed(api, api->GetTensorMutableData(outputs[1], &b), error, size)
            && !failed(api, api->GetTensorMutableData(outputs[2], &s), error, size)) {
            count = elements < MC_MAX_DETECTIONS ? (int)elements : MC_MAX_DETECTIONS;
            memcpy(labels, l, sizeof(int64_t) * count);
            memcpy(boxes, b, sizeof(float) * 4 * count);
            memcpy(scores, s, sizeof(float) * count);
        }
        if (info) api->ReleaseTensorTypeAndShapeInfo(info);
    }
    for (int i = 0; i < 2; i++) if (inputs[i]) api->ReleaseValue(inputs[i]);
    for (int i = 0; i < 3; i++) if (outputs[i]) api->ReleaseValue(outputs[i]);
    return count;
}
