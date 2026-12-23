({
    browse: () => ["browseWords"],
    copy(selection) {
        return selection.entries.map(entry => entry.text + "\t" + entry.reading);
    }
})
