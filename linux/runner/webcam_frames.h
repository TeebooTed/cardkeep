#ifndef RUNNER_WEBCAM_FRAMES_H_
#define RUNNER_WEBCAM_FRAMES_H_

#include <cstddef>
#include <cstdint>
#include <vector>

// Turns raw webcam frames into picture bytes Dart can decode (the QR reader uses
// package:image, the preview Image.memory). No V4L2 or Flutter here, so the
// conversions can be tested on their own.

// A YUYV 4:2:2 frame (two pixels in four bytes: Y0 U Y1 V) as a 24-bit BMP.
// Returns an empty vector if the sizes do not add up.
std::vector<uint8_t> YuyvToBmp(const uint8_t* yuyv, size_t size, int width, int height,
                               int bytes_per_line);

// A webcam MJPEG frame as a JPEG any decoder reads. Many UVC webcams leave out
// the Huffman tables (they all use the standard ones); without them most
// decoders refuse the picture, so the standard tables are put back in after SOI.
// Returns an empty vector if this is not a JPEG.
std::vector<uint8_t> MjpegToJpeg(const uint8_t* data, size_t size);

#endif  // RUNNER_WEBCAM_FRAMES_H_
