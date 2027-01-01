<script>
  import { onMount } from 'svelte';
  import { createSettings } from '#lib/settings.js';

  const settings = createSettings();
  let enabled = $state(true);
  let threshold = $state(15);
  let similarity = $state(0.9);
  let busy = $state(false);
  let message = $state('');
  let messageKind = $state('success');

  async function load() {
    try {
      const value = await settings.load();
      enabled = value.loop_guard_enabled;
      threshold = value.loop_guard_threshold;
      similarity = value.loop_guard_similarity;
      message = '';
    } catch (error) {
      message = error.message;
      messageKind = 'danger';
    }
  }

  async function save(event) {
    event.preventDefault();
    busy = true;
    message = '';
    try {
      const value = await settings.save({ loop_guard_enabled: enabled, loop_guard_threshold: threshold, loop_guard_similarity: similarity });
      enabled = value.loop_guard_enabled;
      threshold = value.loop_guard_threshold;
      similarity = value.loop_guard_similarity;
      message = 'Settings saved';
      messageKind = 'success';
    } catch (error) {
      message = error.message;
      messageKind = 'danger';
    } finally {
      busy = false;
    }
  }

  onMount(() => load());
</script>

<svelte:head><title>Citri — Settings</title></svelte:head>

<main>
  <header class="head">
    <div>
      <h1>Settings</h1>
      <p>Server-backed dashboard settings</p>
    </div>
    <a class="ui-btn" href="/monitor">Back</a>
  </header>

  <section class="card settings-section" aria-labelledby="loop-guard-heading">
    <h2 id="loop-guard-heading">Loop guard</h2>
    <form onsubmit={save}>
      <label class="controls">
        <input type="checkbox" bind:checked={enabled} aria-label="Loop guard enabled" disabled={busy} />
        Enabled
      </label>
      <label class="controls">
        Threshold
        <input type="number" bind:value={threshold} min="1" max="1000" step="1" aria-label="Loop guard threshold" disabled={busy} />
      </label>
      <label class="controls">
        Similarity
        <input type="number" bind:value={similarity} min="0" max="1" step="0.01" aria-label="Loop guard similarity" disabled={busy} />
      </label>
      <button type="submit" class="btn" disabled={busy}>Save</button>
    </form>
    {#if message}
      <p role="status" class={`side-line ${messageKind === 'success' ? 'fg-success' : 'fg-danger'}`}>{message}</p>
    {/if}
  </section>
</main>
