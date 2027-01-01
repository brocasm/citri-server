// Shared inline-confirm behavior (impeccable P2): focus the Confirm button
// when the panel opens, Escape cancels. Used by ControlsView and InfoView.

export function focusConfirm(id) {
  requestAnimationFrame(() => {
    const el = document.getElementById(id);
    if (el) el.focus();
  });
}

export function confirmEscape(event, cancel) {
  if (event.key === 'Escape') cancel();
}