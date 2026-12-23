({
    clear: () => ["backupAndClear"],
    validate(selection) {
        const states = selection.states;
        return states.includes("ready") && states.every(state => state === "ready" || state === "missing")
            ? ["ready"] : [];
    }
})
