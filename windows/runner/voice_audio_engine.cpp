#include "voice_audio_engine.h"

#include <initguid.h>
#include <audioclient.h>
#include <mmdeviceapi.h>
#include <propsys.h>
#include <functiondiscoverykeys_devpkey.h>
#include <tlhelp32.h>
#include <wincrypt.h>
#include <wrl/client.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <limits>
#include <string>
#include <utility>

#include <flutter/event_channel.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

namespace {
using Microsoft::WRL::ComPtr;
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Clock = std::chrono::steady_clock;

constexpr size_t kPreRollSamples = 4800;
constexpr size_t kCaptureFrameSamples = 320;
constexpr size_t kMinimumUtteranceSamples = 3520;
constexpr size_t kMaximumUtteranceSamples = 16000 * 30;

Value MakeEvent(const char* type) {
  return Value(Map{{Value("type"), Value(type)}});
}

const Map* ArgumentsMap(const flutter::MethodCall<Value>& call) {
  const Value* arguments = call.arguments();
  return arguments && std::holds_alternative<Map>(*arguments)
             ? &std::get<Map>(*arguments)
             : nullptr;
}

const Value* Find(const Map* map, const char* key) {
  if (!map) return nullptr;
  const auto it = map->find(Value(key));
  return it == map->end() ? nullptr : &it->second;
}

bool ReadBool(const Map* map, const char* key, bool fallback) {
  const Value* value = Find(map, key);
  return value && std::holds_alternative<bool>(*value)
             ? std::get<bool>(*value)
             : fallback;
}

double ReadNumber(const Map* map, const char* key, double fallback) {
  const Value* value = Find(map, key);
  if (!value) return fallback;
  if (std::holds_alternative<double>(*value)) return std::get<double>(*value);
  const auto integer = value->TryGetLongValue();
  return integer ? static_cast<double>(*integer) : fallback;
}

std::string ReadString(const Map* map, const char* key) {
  const Value* value = Find(map, key);
  return value && std::holds_alternative<std::string>(*value)
             ? std::get<std::string>(*value)
             : std::string();
}

std::string ReadStringArgument(const flutter::MethodCall<Value>& call,
                               const Map* map, const char* key) {
  const Value* arguments = call.arguments();
  if (arguments && std::holds_alternative<std::string>(*arguments)) {
    return std::get<std::string>(*arguments);
  }
  return ReadString(map, key);
}

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return {};
  if (value.size() > static_cast<size_t>(std::numeric_limits<int>::max())) {
    return {};
  }
  const int source_length = static_cast<int>(value.size());
  const int length = MultiByteToWideChar(CP_UTF8, 0, value.c_str(),
                                         source_length, nullptr, 0);
  if (length <= 0) return {};
  std::wstring result(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.c_str(), source_length, result.data(),
                      length);
  return result;
}

std::string WideToUtf8(const wchar_t* value) {
  if (!value || *value == L'\0') return {};
  const size_t wide_length = wcslen(value);
  if (wide_length >
      static_cast<size_t>(std::numeric_limits<int>::max())) {
    return {};
  }
  const int source_length = static_cast<int>(wide_length);
  const int length = WideCharToMultiByte(CP_UTF8, 0, value, source_length,
                                         nullptr, 0, nullptr, nullptr);
  if (length <= 0) return {};
  std::string result(static_cast<size_t>(length), '\0');
  WideCharToMultiByte(CP_UTF8, 0, value, source_length, result.data(), length,
                      nullptr, nullptr);
  return result;
}

std::string DeviceName(IMMDevice* device) {
  ComPtr<IPropertyStore> properties;
  if (!device || FAILED(device->OpenPropertyStore(STGM_READ, &properties))) {
    return {};
  }
  PROPVARIANT name;
  PropVariantInit(&name);
  const HRESULT hr = properties->GetValue(PKEY_Device_FriendlyName, &name);
  std::string result;
  if (SUCCEEDED(hr) && name.vt == VT_LPWSTR) result = WideToUtf8(name.pwszVal);
  PropVariantClear(&name);
  return result;
}

HRESULT SelectDevice(IMMDeviceEnumerator* enumerator, EDataFlow flow,
                     const std::string& requested_id, IMMDevice** device) {
  if (!requested_id.empty()) {
    const std::wstring wide_id = Utf8ToWide(requested_id);
    if (!wide_id.empty() &&
        SUCCEEDED(enumerator->GetDevice(wide_id.c_str(), device))) {
      return S_OK;
    }
  }
  return enumerator->GetDefaultAudioEndpoint(flow, eConsole, device);
}

Value ListAudioDevices() {
  const HRESULT com_result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool uninitialize = SUCCEEDED(com_result);
  ComPtr<IMMDeviceEnumerator> enumerator;
  flutter::EncodableList inputs;
  flutter::EncodableList outputs;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
  if (SUCCEEDED(hr)) {
    for (const EDataFlow flow : {eCapture, eRender}) {
      LPWSTR default_id = nullptr;
      ComPtr<IMMDevice> default_device;
      if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(flow, eConsole,
                                                        &default_device))) {
        default_device->GetId(&default_id);
      }
      ComPtr<IMMDeviceCollection> collection;
      if (SUCCEEDED(enumerator->EnumAudioEndpoints(
              flow, DEVICE_STATE_ACTIVE, &collection))) {
        UINT count = 0;
        collection->GetCount(&count);
        for (UINT index = 0; index < count; ++index) {
          ComPtr<IMMDevice> device;
          LPWSTR id = nullptr;
          if (FAILED(collection->Item(index, &device)) ||
              FAILED(device->GetId(&id))) {
            continue;
          }
          const bool is_default = default_id && wcscmp(id, default_id) == 0;
          Map item{{Value("id"), Value(WideToUtf8(id))},
                   {Value("name"), Value(DeviceName(device.Get()))},
                   {Value("isDefault"), Value(is_default)}};
          (flow == eCapture ? inputs : outputs).push_back(Value(std::move(item)));
          CoTaskMemFree(id);
        }
      }
      if (default_id) CoTaskMemFree(default_id);
    }
  }
  if (uninitialize) CoUninitialize();
  return Value(Map{{Value("inputs"), Value(std::move(inputs))},
                   {Value("outputs"), Value(std::move(outputs))}});
}

std::string UnprotectDpapi(const std::string& ciphertext) {
  if (ciphertext.empty() || ciphertext.size() > MAXDWORD) return {};
  DWORD decoded_size = 0;
  if (!CryptStringToBinaryA(ciphertext.c_str(),
                            static_cast<DWORD>(ciphertext.size()),
                            CRYPT_STRING_BASE64, nullptr, &decoded_size,
                            nullptr, nullptr)) {
    return {};
  }
  std::vector<BYTE> decoded(decoded_size);
  if (!CryptStringToBinaryA(ciphertext.c_str(),
                            static_cast<DWORD>(ciphertext.size()),
                            CRYPT_STRING_BASE64, decoded.data(), &decoded_size,
                            nullptr, nullptr)) {
    return {};
  }
  DATA_BLOB input{decoded_size, decoded.data()};
  DATA_BLOB output{};
  if (!CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &output)) {
    return {};
  }
  std::string result(reinterpret_cast<const char*>(output.pbData),
                     static_cast<size_t>(output.cbData));
  LocalFree(output.pbData);
  return result;
}

std::string FindRunningProcessPath(const std::string& executable_name) {
  const std::wstring target = Utf8ToWide(executable_name);
  if (target.empty()) return {};
  const HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return {};
  PROCESSENTRY32W entry{};
  entry.dwSize = static_cast<DWORD>(sizeof(entry));
  std::string result;
  if (Process32FirstW(snapshot, &entry)) {
    do {
      if (_wcsicmp(entry.szExeFile, target.c_str()) != 0) continue;
      const HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,
                                         FALSE, entry.th32ProcessID);
      if (!process) continue;
      std::vector<wchar_t> path(32768);
      DWORD length = static_cast<DWORD>(path.size());
      if (QueryFullProcessImageNameW(process, 0, path.data(), &length)) {
        path[static_cast<size_t>(length)] = L'\0';
        result = WideToUtf8(path.data());
      }
      CloseHandle(process);
      if (!result.empty()) break;
    } while (Process32NextW(snapshot, &entry));
  }
  CloseHandle(snapshot);
  return result;
}

std::string HResultText(const char* operation, HRESULT result) {
  return std::string(operation) + " failed (HRESULT " +
         std::to_string(static_cast<unsigned long>(result)) + ")";
}

WAVEFORMATEX PcmFormat(WORD channels, DWORD rate) {
  WAVEFORMATEX format{};
  format.wFormatTag = WAVE_FORMAT_PCM;
  format.nChannels = channels;
  format.nSamplesPerSec = rate;
  format.wBitsPerSample = 16;
  format.nBlockAlign = channels * format.wBitsPerSample / 8;
  format.nAvgBytesPerSec = rate * format.nBlockAlign;
  return format;
}

float Rms(const int16_t* samples, size_t count) {
  if (count == 0) return 0.0f;
  double sum = 0.0;
  for (size_t i = 0; i < count; ++i) {
    const double value = static_cast<double>(samples[i]) / 32768.0;
    sum += value * value;
  }
  return static_cast<float>(std::sqrt(sum / static_cast<double>(count)));
}

void WriteLe16(std::vector<uint8_t>& bytes, size_t offset, uint16_t value) {
  bytes[offset] = static_cast<uint8_t>(value);
  bytes[offset + 1] = static_cast<uint8_t>(value >> 8);
}

void WriteLe32(std::vector<uint8_t>& bytes, size_t offset, uint32_t value) {
  for (int i = 0; i < 4; ++i) {
    bytes[offset + static_cast<size_t>(i)] =
        static_cast<uint8_t>(value >> (i * 8));
  }
}
}  // namespace

VoiceAudioEngine::VoiceAudioEngine() = default;
VoiceAudioEngine::~VoiceAudioEngine() { Shutdown(); }

void VoiceAudioEngine::Initialize(HWND hwnd,
                                  flutter::BinaryMessenger* messenger) {
  Shutdown();
  hwnd_ = hwnd;
  messenger_ = messenger;
  const auto* codec = &flutter::StandardMethodCodec::GetInstance();
  method_channel_ =
      std::make_unique<flutter::MethodChannel<Value>>(messenger_,
                                                      "peachtalk/voice_audio",
                                                      codec);
  event_channel_ =
      std::make_unique<flutter::EventChannel<Value>>(
          messenger_, "peachtalk/voice_audio_events", codec);

  event_channel_->SetStreamHandler(
      std::make_unique<flutter::StreamHandlerFunctions<Value>>(
          [this](const Value*, std::unique_ptr<flutter::EventSink<Value>>&& sink) {
            event_sink_ = std::move(sink);
            return nullptr;
          },
          [this](const Value*) {
            event_sink_.reset();
            return nullptr;
          }));

  method_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value>& call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
        const Map* args = ArgumentsMap(call);
        const std::string& method = call.method_name();
        if (method == "startSession") {
          barge_in_enabled_.store(ReadBool(args, "bargeInEnabled", true));
          sensitivity_.store(static_cast<float>(std::clamp(
              ReadNumber(args, "sensitivity", 0.5), 0.0, 1.0)));
          silence_end_ms_.store(static_cast<int>(std::clamp(
              ReadNumber(args, "silenceEndMs", 550.0), 100.0, 5000.0)));
          StartSession(ReadBool(args, "captureMic", true),
                       ReadString(args, "inputDeviceId"),
                       ReadString(args, "outputDeviceId"));
          result->Success();
        } else if (method == "listAudioDevices") {
          result->Success(ListAudioDevices());
        } else if (method == "unprotectDpapi") {
          result->Success(Value(UnprotectDpapi(
              ReadStringArgument(call, args, "ciphertext"))));
        } else if (method == "findRunningProcessPath") {
          result->Success(Value(FindRunningProcessPath(
              ReadStringArgument(call, args, "executableName"))));
        } else if (method == "setMicMuted") {
          mic_muted_.store(ReadBool(args, "muted", false));
          result->Success();
        } else if (method == "updateConfig") {
          barge_in_enabled_.store(ReadBool(
              args, "bargeInEnabled", barge_in_enabled_.load()));
          sensitivity_.store(static_cast<float>(std::clamp(
              ReadNumber(args, "sensitivity", sensitivity_.load()), 0.0,
              1.0)));
          silence_end_ms_.store(static_cast<int>(std::clamp(
              ReadNumber(args, "silenceEndMs", silence_end_ms_.load()),
              100.0, 5000.0)));
          result->Success();
        } else if (method == "pushPcm") {
          const Value* bytes = Find(args, "bytes");
          if (!bytes || !std::holds_alternative<std::vector<uint8_t>>(*bytes)) {
            result->Error("bad_args", "pushPcm requires Uint8List bytes");
            return;
          }
          const auto& pcm = std::get<std::vector<uint8_t>>(*bytes);
          {
            std::lock_guard<std::mutex> lock(render_mutex_);
            render_queue_.insert(render_queue_.end(), pcm.begin(), pcm.end());
          }
          if (!pcm.empty()) is_playing_.store(true);
          result->Success();
        } else if (method == "finishPlayback") {
          FinishPlayback();
          result->Success();
        } else if (method == "stopPlayback") {
          StopPlayback();
          result->Success();
        } else if (method == "stopSession") {
          StopSession();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

void VoiceAudioEngine::HandlePendingEvents() {
  std::deque<Value> events;
  {
    std::lock_guard<std::mutex> lock(event_mutex_);
    events.swap(pending_events_);
  }
  if (!event_sink_) return;
  for (const auto& event : events) event_sink_->Success(event);
}

void VoiceAudioEngine::Shutdown() {
  StopSession();
  if (method_channel_) method_channel_->SetMethodCallHandler(nullptr);
  if (event_channel_) event_channel_->SetStreamHandler(nullptr);
  event_sink_.reset();
  method_channel_.reset();
  event_channel_.reset();
  messenger_ = nullptr;
  hwnd_ = nullptr;
  std::lock_guard<std::mutex> lock(event_mutex_);
  pending_events_.clear();
}

void VoiceAudioEngine::StartSession(bool capture_mic,
                                    std::string input_device_id,
                                    std::string output_device_id) {
  StopSession();
  {
    std::lock_guard<std::mutex> lock(device_mutex_);
    input_device_id_ = std::move(input_device_id);
    output_device_id_ = std::move(output_device_id);
    active_input_name_.clear();
    active_output_name_.clear();
    capture_requested_ = capture_mic;
    input_initialized_ = false;
    output_initialized_ = false;
    session_info_posted_ = false;
  }
  session_running_.store(true);
  render_running_.store(true);
  render_thread_ = std::thread(&VoiceAudioEngine::RenderLoop, this);
  if (capture_mic) {
    capture_running_.store(true);
    capture_thread_ = std::thread(&VoiceAudioEngine::CaptureLoop, this);
  }
}

void VoiceAudioEngine::SetActiveDeviceName(bool is_input, std::string name) {
  std::lock_guard<std::mutex> lock(device_mutex_);
  (is_input ? active_input_name_ : active_output_name_) = std::move(name);
  (is_input ? input_initialized_ : output_initialized_) = true;
  if (!session_info_posted_ && output_initialized_ &&
      (!capture_requested_ || input_initialized_)) {
    session_info_posted_ = true;
    PostEvent(Value(Map{{Value("type"), Value("sessionInfo")},
                        {Value("inputName"), Value(active_input_name_)},
                        {Value("outputName"), Value(active_output_name_)}}));
  }
}

void VoiceAudioEngine::StopSession() {
  session_running_.store(false);
  render_running_.store(false);
  capture_running_.store(false);
  if (render_thread_.joinable()) render_thread_.join();
  if (capture_thread_.joinable()) capture_thread_.join();
  StopPlayback();
  mic_level_.store(0.0f);
  pre_roll_.clear();
  capture_buffer_.clear();
  user_speaking_ = false;
}

void VoiceAudioEngine::StopPlayback() {
  {
    std::lock_guard<std::mutex> lock(render_mutex_);
    render_queue_.clear();
  }
  eof_signaled_.store(false);
  is_playing_.store(false);
  playback_level_.store(0.0f);
  reset_render_requested_.store(true);
}

void VoiceAudioEngine::FinishPlayback() { eof_signaled_.store(true); }

void VoiceAudioEngine::PostEvent(Value event) {
  {
    std::lock_guard<std::mutex> lock(event_mutex_);
    pending_events_.push_back(std::move(event));
  }
  if (hwnd_) PostMessage(hwnd_, kVoiceAudioEventMessage, 0, 0);
}

void VoiceAudioEngine::PostError(const char* message) {
  PostEvent(Value(Map{{Value("type"), Value("error")},
                      {Value("message"), Value(message)}}));
}

void VoiceAudioEngine::RenderLoop() {
  const HRESULT com_result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool uninitialize = SUCCEEDED(com_result);
  ComPtr<IMMDeviceEnumerator> enumerator;
  ComPtr<IMMDevice> device;
  ComPtr<IAudioClient> client;
  ComPtr<IAudioRenderClient> render;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
  std::string requested_device_id;
  {
    std::lock_guard<std::mutex> lock(device_mutex_);
    requested_device_id = output_device_id_;
  }
  if (SUCCEEDED(hr)) {
    hr = SelectDevice(enumerator.Get(), eRender, requested_device_id, &device);
  }
  if (SUCCEEDED(hr)) hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL,
                                           nullptr, &client);
  WAVEFORMATEX format = PcmFormat(1, 24000);
  if (SUCCEEDED(hr)) {
    hr = client->Initialize(
        AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
            AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
        400000, 0, &format, nullptr);
  }
  UINT32 buffer_frames = 0;
  if (SUCCEEDED(hr)) hr = client->GetBufferSize(&buffer_frames);
  if (SUCCEEDED(hr)) hr = client->GetService(IID_PPV_ARGS(&render));
  if (SUCCEEDED(hr)) hr = client->Start();
  if (FAILED(hr)) {
    PostError(HResultText("WASAPI render initialization", hr).c_str());
    render_running_.store(false);
    if (uninitialize) CoUninitialize();
    return;
  }
  SetActiveDeviceName(false, DeviceName(device.Get()));

  bool tail_active = false;
  Clock::time_point tail_started{};
  while (render_running_.load()) {
    if (reset_render_requested_.exchange(false)) {
      client->Stop();
      client->Reset();
      client->Start();
      tail_active = false;
    }
    UINT32 padding = 0;
    if (FAILED(client->GetCurrentPadding(&padding))) break;
    const UINT32 available = buffer_frames - padding;
    if (available > 0) {
      BYTE* destination = nullptr;
      if (FAILED(render->GetBuffer(available, &destination))) break;
      const size_t byte_count = static_cast<size_t>(available) * 2;
      size_t copied = 0;
      {
        std::lock_guard<std::mutex> lock(render_mutex_);
        copied = std::min(byte_count, render_queue_.size());
        for (size_t i = 0; i < copied; ++i) {
          destination[i] = render_queue_.front();
          render_queue_.pop_front();
        }
      }
      if (copied < byte_count) {
        std::memset(destination + copied, 0, byte_count - copied);
      }
      playback_level_.store(
          copied >= 2 ? Rms(reinterpret_cast<const int16_t*>(destination),
                            copied / 2)
                      : 0.0f);
      const DWORD flags = copied == 0 ? AUDCLNT_BUFFERFLAGS_SILENT : 0;
      if (FAILED(render->ReleaseBuffer(available, flags))) break;
    }

    bool empty = false;
    {
      std::lock_guard<std::mutex> lock(render_mutex_);
      empty = render_queue_.empty();
    }
    if (eof_signaled_.load() && empty) {
      if (!tail_active) {
        tail_active = true;
        tail_started = Clock::now();
      } else if (Clock::now() - tail_started >= std::chrono::milliseconds(120)) {
        eof_signaled_.store(false);
        is_playing_.store(false);
        playback_level_.store(0.0f);
        tail_active = false;
        PostEvent(MakeEvent("playbackFinished"));
      }
    } else {
      tail_active = false;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(4));
  }
  client->Stop();
  render_running_.store(false);
  if (uninitialize) CoUninitialize();
}

void VoiceAudioEngine::CaptureLoop() {
  const HRESULT com_result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool uninitialize = SUCCEEDED(com_result);
  ComPtr<IMMDeviceEnumerator> enumerator;
  ComPtr<IMMDevice> device;
  ComPtr<IAudioClient> client;
  ComPtr<IAudioCaptureClient> capture;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, IID_PPV_ARGS(&enumerator));
  std::string requested_device_id;
  {
    std::lock_guard<std::mutex> lock(device_mutex_);
    requested_device_id = input_device_id_;
  }
  if (SUCCEEDED(hr)) {
    hr = SelectDevice(enumerator.Get(), eCapture, requested_device_id, &device);
  }
  if (SUCCEEDED(hr)) hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL,
                                           nullptr, &client);
  WAVEFORMATEX format = PcmFormat(1, 16000);
  if (SUCCEEDED(hr)) {
    hr = client->Initialize(
        AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
            AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
        400000, 0, &format, nullptr);
  }
  if (SUCCEEDED(hr)) hr = client->GetService(IID_PPV_ARGS(&capture));
  if (SUCCEEDED(hr)) hr = client->Start();
  if (FAILED(hr)) {
    PostError(HResultText("WASAPI capture initialization", hr).c_str());
    capture_running_.store(false);
    if (uninitialize) CoUninitialize();
    return;
  }
  SetActiveDeviceName(true, DeviceName(device.Get()));

  std::vector<int16_t> pending;
  while (capture_running_.load()) {
    UINT32 packet_frames = 0;
    if (FAILED(capture->GetNextPacketSize(&packet_frames))) break;
    while (packet_frames > 0) {
      BYTE* data = nullptr;
      UINT32 frames = 0;
      DWORD flags = 0;
      if (FAILED(capture->GetBuffer(&data, &frames, &flags, nullptr, nullptr))) {
        capture_running_.store(false);
        break;
      }
      const size_t old_size = pending.size();
      pending.resize(old_size + frames);
      if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0) {
        std::fill(pending.begin() + static_cast<std::ptrdiff_t>(old_size),
                  pending.end(), static_cast<int16_t>(0));
      } else {
        std::memcpy(pending.data() + old_size, data,
                    static_cast<size_t>(frames) * sizeof(int16_t));
      }
      capture->ReleaseBuffer(frames);
      if (FAILED(capture->GetNextPacketSize(&packet_frames))) {
        packet_frames = 0;
      }
    }
    while (pending.size() >= kCaptureFrameSamples) {
      ProcessCaptureFrame(pending.data(), kCaptureFrameSamples);
      pending.erase(pending.begin(),
                    pending.begin() +
                        static_cast<std::ptrdiff_t>(kCaptureFrameSamples));
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
  client->Stop();
  capture_running_.store(false);
  if (uninitialize) CoUninitialize();
}

void VoiceAudioEngine::ProcessCaptureFrame(const int16_t* samples,
                                            size_t count) {
  if (mic_muted_.load()) {
    mic_level_.store(0.0f);
    speech_frames_ = barge_frames_ = silence_frames_ = 0;
    return;
  }
  const float rms = std::clamp(Rms(samples, count), 0.0f, 1.0f);
  mic_level_.store(rms);
  for (size_t i = 0; i < count; ++i) {
    pre_roll_.push_back(samples[i]);
    if (pre_roll_.size() > kPreRollSamples) pre_roll_.pop_front();
  }
  if (!user_speaking_) {
    noise_floor_ = std::clamp(noise_floor_ * 0.995f + rms * 0.005f,
                              0.0004f, 0.12f);
  }

  bool begin_speech = false;
  if (!user_speaking_ && barge_in_enabled_.load() && is_playing_.load()) {
    const float raw_threshold =
        std::max(noise_floor_ * 2.2f + 0.006f,
                 playback_level_.load() * 0.35f) *
        (1.5f - sensitivity_.load());
    const float threshold = std::clamp(raw_threshold, 0.006f, 0.35f);
    barge_frames_ = rms > threshold ? barge_frames_ + 1 : 0;
    if (barge_frames_ >= 6) {
      StopPlayback();
      PostEvent(MakeEvent("bargeIn"));
      begin_speech = true;
    }
  } else {
    barge_frames_ = 0;
  }

  const float start_threshold =
      std::max(noise_floor_ * 2.4f + 0.003f, 0.003f);
  if (!user_speaking_ && !begin_speech) {
    speech_frames_ = rms > start_threshold ? speech_frames_ + 1 : 0;
    begin_speech = speech_frames_ >= 3;
  }
  if (begin_speech) {
    user_speaking_ = true;
    utterance_peak_rms_ = rms;
    speech_frames_ = barge_frames_ = silence_frames_ = 0;
    capture_buffer_.assign(pre_roll_.begin(), pre_roll_.end());
    PostEvent(MakeEvent("speechStart"));
  }

  if (user_speaking_) {
    capture_buffer_.insert(capture_buffer_.end(), samples, samples + count);
    if (rms > utterance_peak_rms_) utterance_peak_rms_ = rms;
    const float end_threshold =
        std::max(noise_floor_ * 1.8f + 0.002f, utterance_peak_rms_ * 0.25f);
    silence_frames_ = rms > end_threshold ? 0 : silence_frames_ + 1;
    const int silence_ms = silence_frames_ * 20;
    if (silence_ms >= silence_end_ms_.load() ||
        capture_buffer_.size() >= kMaximumUtteranceSamples) {
      CompleteUtterance();
    }
  }

  if (++level_frames_ >= 3) {
    level_frames_ = 0;
    PostEvent(Value(Map{
        {Value("type"), Value("level")},
        {Value("micLevel"), Value(static_cast<double>(mic_level_.load()))},
        {Value("playbackLevel"),
         Value(static_cast<double>(playback_level_.load()))},
        {Value("isUserSpeaking"), Value(user_speaking_)},
        {Value("isPlaying"), Value(is_playing_.load())},
    }));
  }
}

void VoiceAudioEngine::CompleteUtterance() {
  if (capture_buffer_.size() >= kMinimumUtteranceSamples) {
    int32_t peak = 0;
    for (int16_t sample : capture_buffer_) {
      const int32_t magnitude = std::abs(static_cast<int32_t>(sample));
      if (magnitude > peak) peak = magnitude;
    }
    if (peak > 40 && peak < 24000) {
      const float gain = std::min(24000.0f / static_cast<float>(peak), 15.0f);
      for (int16_t& sample : capture_buffer_) {
        const float boosted = std::clamp(
            static_cast<float>(sample) * gain, -32767.0f, 32767.0f);
        sample = static_cast<int16_t>(boosted);
      }
    }
    const uint32_t data_size =
        static_cast<uint32_t>(capture_buffer_.size() * sizeof(int16_t));
    std::vector<uint8_t> wav(44 + data_size);
    std::memcpy(wav.data(), "RIFF", 4);
    WriteLe32(wav, 4, 36 + data_size);
    std::memcpy(wav.data() + 8, "WAVEfmt ", 8);
    WriteLe32(wav, 16, 16);
    WriteLe16(wav, 20, 1);
    WriteLe16(wav, 22, 1);
    WriteLe32(wav, 24, 16000);
    WriteLe32(wav, 28, 32000);
    WriteLe16(wav, 32, 2);
    WriteLe16(wav, 34, 16);
    std::memcpy(wav.data() + 36, "data", 4);
    WriteLe32(wav, 40, data_size);
    std::memcpy(wav.data() + 44, capture_buffer_.data(), data_size);
    PostEvent(Value(Map{{Value("type"), Value("utterance")},
                        {Value("wavBytes"), Value(std::move(wav))}}));
  }
  capture_buffer_.clear();
  user_speaking_ = false;
  utterance_peak_rms_ = 0.0f;
  speech_frames_ = barge_frames_ = silence_frames_ = 0;
}
