const MESSAGES = Object.freeze({
  invalid_settings: 'Invalid settings',
  conf_write_failed: 'Settings could not be saved',
  unauthorized: 'Not signed in'
});

export function createSettings(options = {}) {
  const { settingsUrl = '/control/settings', fetchImpl = fetch } = options;

  async function request(init = {}) {
    let response;
    try {
      response = await fetchImpl(settingsUrl, {
        cache: 'no-store',
        credentials: 'same-origin',
        ...init
      });
    } catch {
      throw new Error('Settings unavailable');
    }
    if (!response?.ok) {
      let code = null;
      try {
        const body = await response.json();
        if (body && typeof body.code === 'string') code = body.code;
      } catch { /* unparseable error body: use the generic message */ }
      throw new Error(MESSAGES[code] || 'Settings unavailable');
    }
    return response.json();
  }

  async function load() {
    const value = await request();
    return {
      busy_strict: value.busy_strict === true,
      auto_switch: value.auto_switch === true,
      loop_guard_enabled: value.loop_guard_enabled === true,
      loop_guard_threshold: value.loop_guard_threshold,
      loop_guard_similarity: value.loop_guard_similarity
    };
  }

  function save({ loop_guard_enabled, loop_guard_threshold, loop_guard_similarity }) {
    return request({
      method: 'PUT',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ loop_guard_enabled, loop_guard_threshold, loop_guard_similarity })
    }).then((value) => ({
      loop_guard_enabled: value.loop_guard_enabled === true,
      loop_guard_threshold: value.loop_guard_threshold,
      loop_guard_similarity: value.loop_guard_similarity
    }));
  }

  return { load, save };
}
