({
    read: () => ["readPreferences"],
    set: function (p) { return ['adjustWordFrequency', 'showAssociatedWords'].includes(p.key) ? [p.key] : []; }
})
