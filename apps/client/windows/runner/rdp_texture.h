#ifndef RUNNER_RDP_TEXTURE_H_
#define RUNNER_RDP_TEXTURE_H_

#include <flutter/flutter_engine.h>

#include <memory>

class RdpTextureChannel {
 public:
  explicit RdpTextureChannel(flutter::FlutterEngine* engine);
  ~RdpTextureChannel();

 private:
  struct State;
  std::unique_ptr<State> state_;
};

#endif
