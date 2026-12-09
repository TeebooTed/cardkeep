#ifndef RUNNER_WEBCAM_CHANNEL_H_
#define RUNNER_WEBCAM_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>

// Answers `cardkeep/webcam` (open/frame/close) with the first V4L2 camera.
void webcam_channel_register(FlBinaryMessenger* messenger);

// Lets go of the camera and the channel when the app shuts down.
void webcam_channel_dispose();

#endif  // RUNNER_WEBCAM_CHANNEL_H_
