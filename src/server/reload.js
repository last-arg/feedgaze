// Source: https://github.com/lalinsky/dusty/blob/main/src/dev.zig
(function(){
    const reload = document.currentScript.dataset.reload;
    document.addEventListener("DOMContentLoaded", function() {
        let events = null;
        const connect = () => {
            events = new EventSource("//localhost:3888/sse");
            events.addEventListener("reload", (e) => {
                if (e.data !== reload) location.reload();
            });
        };

        // Hidden tabs let go of their connection, since browsers allow only
        // a few per host over HTTP/1.1.
        document.addEventListener("visibilitychange", () => {
            if (document.hidden) {
                events?.close();
                events = null;
            } else if (!events) {
                connect();
            }
        });
        if (!document.hidden) connect();
    });
})();
