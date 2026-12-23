({
    create: () => ["createInputBackup"],
    validate(selection) {
        const states = selection.states;
        const available = state => state === "ready" || state === "locked";
        return states.some(available) && states.every(state => available(state) || state === "missing")
            ? ["ready"] : [];
    }
})
