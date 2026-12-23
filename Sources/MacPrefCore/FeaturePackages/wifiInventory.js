({
    list: () => ["readWiFi"],
    filter(query) {
        return query.networks
            .filter(network => network.matchesName && (query.state === "all" || network.state === query.state))
            .map(network => network.id);
    }
})
