# frozen_string_literal: true
# Production config.ru for the Oracomputing Muse-Glimmer-1.5-30B-Ora engine
# (3.1bpw). Same wiring as config_muse.ru (dashboard middleware + Citri server
# on the same port); the router starts it as backend `ora`.
#
# Engine parameters are literals here — edit this file to change them.
# allowed_host comes from the install conf (Citri::Dashboard::Config).
#
require 'citri'
require 'citri/launcher'
require 'citri/server'
require 'citri/dashboard'
# Models this engine serves (read read-only by Citri::Router::Catalog; no eval).
MODELS = ['Muse-Glimmer-1.5-30B-Ora-3.1bpw', 'ora']
# The Ora repo ships only the model and the DFlash-2 drafter, so the three
# files are resolved individually through Citri::HFCache (download + resume,
# same cache layout as the presets). The drafter is Meta's unmodified INT4
# file, also present in the Ora repo; the mmproj is the INT4 vision
# projector already used by config_muse.ru (the Ora README's Unsloth BF16
# projector is not downloaded here).
engine = Citri::Launcher.load_engine('MuseGlimmer15/RX7900XTX').new(
  model: Citri::HFCache.fetch('Oracomputing/Muse-Glimmer-1.5-30B-Ora-GGUF',
                              'Muse-Glimmer-1.5-30B-Ora-3.1bpw.gguf'),
  draft: Citri::HFCache.fetch('Oracomputing/Muse-Glimmer-1.5-30B-Ora-GGUF',
                              'dflash-Muse-Glimmer-1.5-30B-INT4-Q4_K.gguf'),
  mmproj: Citri::HFCache.fetch('meta-models/Muse-Glimmer-1.5-30B-GGUF',
                               'mmproj-Muse-Glimmer-1.5-30B-INT4.gguf'),
  # The 3.1bpw Ora GGUF has varying scales within 256-weight blocks, so the
  # fast Q4_K recode is impossible; recode: false runs the main model natively
  # (the Q4_K drafter stays recodable).
  context_size: 262_144, reasoning: 'high', cache_size: 6144, recode: false
)
warn "REAL_ENGINE_READY model=#{engine.model_id} ctx=#{engine.context_size}"
use Citri::Dashboard::Publisher, engine,
    allowed_host: Citri::Dashboard::Config.load['CITRI_ALLOWED_HOST'], mode: 'production'
run Citri::Server.app(engine, host: nil)
