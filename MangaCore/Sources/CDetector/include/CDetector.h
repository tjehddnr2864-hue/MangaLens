#pragma once
#include <stddef.h>
#include <stdint.h>

/// ONNX Runtime을 감싼 최소한의 C 인터페이스. 실패하면 error에 이유를 쓴다.
typedef struct MCDetector MCDetector;

enum { MC_INPUT_SIDE = 640, MC_MAX_DETECTIONS = 300 };

MCDetector *_Nullable mc_detector_create(const char *_Nonnull model_path, int threads, int low_memory,
                                         char *_Nonnull error, size_t error_size);
void mc_detector_free(MCDetector *_Nullable detector);

/// pixels: RGB, 채널 우선, 3 * 640 * 640개. boxes: 원본 px 기준 x0, y0, x1, y1.
/// 돌려주는 값은 검출 수, 실패하면 -1.
int mc_detector_run(MCDetector *_Nonnull detector, float *_Nonnull pixels, int64_t width, int64_t height,
                    int64_t *_Nonnull labels, float *_Nonnull boxes, float *_Nonnull scores,
                    char *_Nonnull error, size_t error_size);
