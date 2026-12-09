#include "webcam_channel.h"

#include <errno.h>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <cstring>
#include <string>
#include <vector>

#include "webcam_frames.h"

// The Linux webcam for reading the phone's pairing QR code. The `camera` plugin
// has no Linux side, so the runner answers `cardkeep/webcam` itself over V4L2
// (NativeWebcamSource in lib/features/sync/webcam/native_webcam_source.dart):
//
//   open  -> "ready" | "none" | "denied" | "busy"
//   frame -> the newest picture (BMP from YUYV, or JPEG from MJPEG), or null
//   close -> stops the camera and lets go of it
//
// Frames are only converted when Dart asks (three or four times a second), and
// nothing is written to disk.

namespace {

constexpr int kWidth = 1280;
constexpr int kHeight = 720;
constexpr int kBuffers = 4;
constexpr int kFrameWaitMs = 500;

struct Buffer {
  void* start = MAP_FAILED;
  size_t length = 0;
};

struct Camera {
  int fd = -1;
  uint32_t format = 0;
  int width = 0;
  int height = 0;
  int bytes_per_line = 0;
  std::vector<Buffer> buffers;
  bool streaming = false;
};

Camera camera;
FlMethodChannel* channel = nullptr;

int Xioctl(int fd, unsigned long request, void* arg) {
  int r;
  do {
    r = ioctl(fd, request, arg);
  } while (r == -1 && errno == EINTR);
  return r;
}

void CloseCamera() {
  if (camera.fd < 0) return;
  if (camera.streaming) {
    v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    Xioctl(camera.fd, VIDIOC_STREAMOFF, &type);
  }
  for (auto& b : camera.buffers) {
    if (b.start != MAP_FAILED) munmap(b.start, b.length);
  }
  close(camera.fd);
  camera = Camera();
}

// Tries a pixel format at 1280x720; the driver may pick a nearby size.
bool TrySetFormat(int fd, uint32_t pixel_format) {
  v4l2_format fmt = {};
  fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
  fmt.fmt.pix.width = kWidth;
  fmt.fmt.pix.height = kHeight;
  fmt.fmt.pix.pixelformat = pixel_format;
  fmt.fmt.pix.field = V4L2_FIELD_ANY;
  if (Xioctl(fd, VIDIOC_S_FMT, &fmt) == -1) return false;
  if (fmt.fmt.pix.pixelformat != pixel_format) return false;
  camera.format = pixel_format;
  camera.width = static_cast<int>(fmt.fmt.pix.width);
  camera.height = static_cast<int>(fmt.fmt.pix.height);
  camera.bytes_per_line = static_cast<int>(fmt.fmt.pix.bytesperline);
  return true;
}

// Opens the first video capture device. Laptops list a second "metadata" node
// per camera (/dev/video1), which cannot capture, so each one is checked.
std::string OpenCamera() {
  CloseCamera();
  bool any = false, denied = false;
  for (int i = 0; i < 16; i++) {
    const std::string path = "/dev/video" + std::to_string(i);
    if (access(path.c_str(), F_OK) != 0) continue;
    any = true;
    const int fd = open(path.c_str(), O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
      if (errno == EACCES || errno == EPERM) denied = true;
      continue;
    }
    v4l2_capability cap = {};
    const uint32_t caps = Xioctl(fd, VIDIOC_QUERYCAP, &cap) == 0
                              ? (cap.capabilities & V4L2_CAP_DEVICE_CAPS ? cap.device_caps : cap.capabilities)
                              : 0;
    if (!(caps & V4L2_CAP_VIDEO_CAPTURE) || !(caps & V4L2_CAP_STREAMING)) {
      close(fd);
      continue;
    }
    camera.fd = fd;
    break;
  }
  if (camera.fd < 0) return denied ? "denied" : (any ? "none" : "none");

  // YUYV is offered by nearly every UVC webcam and needs no decoding; MJPEG is the fallback.
  if (!TrySetFormat(camera.fd, V4L2_PIX_FMT_YUYV) && !TrySetFormat(camera.fd, V4L2_PIX_FMT_MJPEG)) {
    CloseCamera();
    return "busy";
  }

  v4l2_requestbuffers req = {};
  req.count = kBuffers;
  req.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
  req.memory = V4L2_MEMORY_MMAP;
  if (Xioctl(camera.fd, VIDIOC_REQBUFS, &req) == -1 || req.count < 2) {
    CloseCamera();
    return "busy";
  }
  camera.buffers.resize(req.count);
  for (uint32_t i = 0; i < req.count; i++) {
    v4l2_buffer buf = {};
    buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    buf.memory = V4L2_MEMORY_MMAP;
    buf.index = i;
    if (Xioctl(camera.fd, VIDIOC_QUERYBUF, &buf) == -1) {
      CloseCamera();
      return "busy";
    }
    camera.buffers[i].length = buf.length;
    camera.buffers[i].start =
        mmap(nullptr, buf.length, PROT_READ | PROT_WRITE, MAP_SHARED, camera.fd, buf.m.offset);
    if (camera.buffers[i].start == MAP_FAILED || Xioctl(camera.fd, VIDIOC_QBUF, &buf) == -1) {
      CloseCamera();
      return "busy";
    }
  }
  v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
  if (Xioctl(camera.fd, VIDIOC_STREAMON, &type) == -1) {
    // EBUSY: another app holds the camera.
    CloseCamera();
    return "busy";
  }
  camera.streaming = true;
  return "ready";
}

// The newest frame: waits for one, then drains any newer ones so the picture is
// current rather than the oldest in the queue.
std::vector<uint8_t> NextFrame() {
  if (camera.fd < 0 || !camera.streaming) return {};
  pollfd p = {camera.fd, POLLIN, 0};
  if (poll(&p, 1, kFrameWaitMs) <= 0) return {};
  v4l2_buffer newest = {};
  bool have = false;
  for (;;) {
    v4l2_buffer buf = {};
    buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    buf.memory = V4L2_MEMORY_MMAP;
    if (Xioctl(camera.fd, VIDIOC_DQBUF, &buf) == -1) break;  // EAGAIN: none left
    if (have) Xioctl(camera.fd, VIDIOC_QBUF, &newest);
    newest = buf;
    have = true;
  }
  if (!have) return {};
  std::vector<uint8_t> out;
  if (!(newest.flags & V4L2_BUF_FLAG_ERROR) && newest.index < camera.buffers.size()) {
    const auto* data = static_cast<const uint8_t*>(camera.buffers[newest.index].start);
    out = camera.format == V4L2_PIX_FMT_YUYV
              ? YuyvToBmp(data, newest.bytesused, camera.width, camera.height, camera.bytes_per_line)
              : MjpegToJpeg(data, newest.bytesused);
  }
  Xioctl(camera.fd, VIDIOC_QBUF, &newest);
  return out;
}

void HandleCall(FlMethodChannel*, FlMethodCall* call, gpointer) {
  const gchar* method = fl_method_call_get_name(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(method, "open") == 0) {
    const std::string result = OpenCamera();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(fl_value_new_string(result.c_str())));
  } else if (strcmp(method, "frame") == 0) {
    const std::vector<uint8_t> frame = NextFrame();
    g_autoptr(FlValue) value =
        frame.empty() ? fl_value_new_null() : fl_value_new_uint8_list(frame.data(), frame.size());
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(value));
  } else if (strcmp(method, "close") == 0) {
    CloseCamera();
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

}  // namespace

void webcam_channel_register(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel = fl_method_channel_new(messenger, "cardkeep/webcam", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, HandleCall, nullptr, nullptr);
}

void webcam_channel_dispose() {
  CloseCamera();
  g_clear_object(&channel);
}
