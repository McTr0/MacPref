({
    apply: function (p) { if (p.undo) return ['undoAutoJoin']; return [p.enabled ? 'enableAutoJoin' : 'disableAutoJoin']; }
})
