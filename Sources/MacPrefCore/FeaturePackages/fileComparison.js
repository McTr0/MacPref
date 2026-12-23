({
    snapshot(request) { return [request.compare ? "compare" : "baseline"]; },
    compare(pair) {
        const known = ["ready", "locked", "missing"];
        if (!pair.before) return ["noBaseline"];
        if (!known.includes(pair.before) || !known.includes(pair.after)) return ["unknown"];
        if (pair.after === "missing") return [pair.before === "missing" ? "absent" : "removed"];
        if (pair.before === "missing") return ["created"];
        if (!pair.oldDigest || !pair.newDigest) return ["unknown"];
        return [pair.oldDigest === pair.newDigest ? "unchanged" : "changed"];
    }
})
