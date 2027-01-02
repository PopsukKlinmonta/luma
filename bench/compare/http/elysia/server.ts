import { Elysia } from 'elysia'

const portArg = process.argv[2]
const mode = process.argv[3]
const port = Number(portArg)
if (!portArg || !/^\d+$/.test(portArg) || !Number.isInteger(port) || port < 1 || port > 65535) {
    console.error(`invalid port: ${portArg ?? '(missing)'} (expected integer 1..65535)`)
    process.exit(1)
}
if (mode !== 'http_epoll' && mode !== 'http_fast') {
    console.error(`invalid mode: ${mode ?? '(missing)'} (expected 'http_epoll' or 'http_fast')`)
    process.exit(1)
}

const fast = mode === 'http_fast'
const response = new Response(fast ? '{"message":"Hello, World!"}' : '{"ok":true}\n', {
    headers: { 'Content-Type': 'application/json' }
})

new Elysia()
    .get(fast ? '/json' : '/health', response)
    .get('/', response.clone())
    .listen({ hostname: '127.0.0.1', port })
