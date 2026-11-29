// A joined channel and a reconciled command receipt can arrive in either order.
const checks = new Map()
let transport

function renderState() {
  if (transport) {
    document.documentElement.dataset.connection =
      transport === "online" && checks.size ? "checking" : transport
  } else {
    delete document.documentElement.dataset.connection
  }
}

export function setTransportState(state) {
  transport = state
  renderState()
}

export function beginRecovery(hook) {
  const generation = Symbol()
  checks.set(hook, generation)
  renderState()
  return () => {
    if (checks.get(hook) === generation) endRecovery(hook)
  }
}

export function endRecovery(hook) {
  checks.delete(hook)
  renderState()
}
