({
    restart: function (p) { return ['SCIM', 'TCIM'].includes(p.family) ? [p.family] : []; }
})
