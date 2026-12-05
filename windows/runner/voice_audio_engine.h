#ifndef RUNNER_VOICE_AUDIO_ENGINE_H_
#define RUNNER_VOICE_AUDIO_ENGINE_H_

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <flutter/encodable_value.h>

namespace flutter {
class BinaryMessenger;
template <typename T>
class EventChannel;
template <typename T>
class EventSink;
template <typename T>
class MethodChannel;
}  // namespace flutter

constexpr UINT kVoiceAudioEventMessage = WM_APP + 0x42;

class VoiceAudioEngine {
 public:
  VoiceAudioEngine();
  ~VoiceAudioEngine();

  VoiceAudioEngine(const VoiceAudioEngine&) = delete;
  VoiceAudioEngine& operator=(const VoiceAudioEngine&) = delete;

  void Initialize(HWND hwnd, flutter::BinaryMessenger* messenger);
  void HandlePendingEvents();
  void Shutdown();

 private:
  void StartSession(bool capture_mic, std::string input_device_id,
                    std::string output_device_id);
  void StopSession();
  void StopPlayback();
  void FinishPlayback();
  void RenderLoop();
  void CaptureLoop();
  void ProcessCaptureFrame(const int16_t* samples, size_t count);
  void CompleteUtterance();
  void PostEvent(flutter::EncodableValue event);
  void PostError(const char* message);
  void SetActiveDeviceName(bool is_input, std::string name);

  HWND hwnd_ = nullptr;
  flutter::BinaryMessenger* messenger_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> method_channel_;
  std::unique_ptr<flutter::EventChannel<flutter::EncodableValue>> event_channel_;
  std::unique_ptr<flutter::EventSink<flutter::EncodableValue>> event_sink_;

  std::mutex event_mutex_;
  std::deque<flutter::EncodableValue> pending_events_;
  std::mutex render_mutex_;
  std::deque<uint8_t> render_queue_;
  std::thread render_thread_;
  std::thread capture_thread_;
  std::mutex device_mutex_;
  std::string input_device_id_;
  std::string output_device_id_;
  std::string active_input_name_;
  std::string active_output_name_;
  bool capture_requested_ = false;
  bool input_initialized_ = false;
  bool output_initialized_ = false;
  bool session_info_posted_ = false;

  std::atomic<bool> session_running_{false};
  std::atomic<bool> render_running_{false};
  std::atomic<bool> capture_running_{false};
  std::atomic<bool> reset_render_requested_{false};
  std::atomic<bool> is_playing_{false};
  std::atomic<float> playback_level_{0.0f};
  std::atomic<float> mic_level_{0.0f};
  std::atomic<bool> mic_muted_{false};
  std::atomic<bool> barge_in_enabled_{true};
  std::atomic<float> sensitivity_{0.5f};
  std::atomic<int> silence_end_ms_{550};
  std::atomic<bool> eof_signaled_{false};

  std::deque<int16_t> pre_roll_;
  std::vector<int16_t> capture_buffer_;
  float noise_floor_ = 0.002f;
  float utterance_peak_rms_ = 0.0f;
  bool user_speaking_ = false;
  int speech_frames_ = 0;
  int barge_frames_ = 0;
  int silence_frames_ = 0;
  int level_frames_ = 0;
};

#endif  // RUNNER_VOICE_AUDIO_ENGINE_H_
