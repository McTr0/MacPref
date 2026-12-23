({
    apply(selection) {
        const steps = [];
        if (selection.system) steps.push("quarantineSystem");
        if (selection.user) steps.push("quarantineUser");
        return steps;
    }
})
