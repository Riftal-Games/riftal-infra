'use strict'
// One offline-mode login to 127.0.0.1:19132, printing what the server answers
// as `CLIENT <event>` lines for release-rehearsal-lib.sh's refusal_check. Runs
// in the pinned devtools image, whose bot modules bind the socket to loopback
// and map the server's version token.
//
//   node refused-login.js <server version token> <username>

const { transportOptions } = require('/devtools/bot/loopback')
const { dropIdentityClaim } = require('/devtools/bot/self-signed')
const { VERSION_BY_TOKEN } = require('/devtools/bot/protocol')
const bedrock = require('/devtools/node_modules/bedrock-protocol')

const say = line => console.log(`CLIENT ${line}`)
const [token, username] = process.argv.slice(2)
const version = VERSION_BY_TOKEN[token]
if (!version) {
  say(`error the devtools image speaks no protocol for ${token}`)
  process.exit(1)
}

const client = bedrock.createClient({
  host: '127.0.0.1',
  port: 19132,
  username,
  offline: true,
  version,
  // The server's ClientData requires ProfileHash and warns on the other two.
  skinData: { ProfileHash: username, PlayFabId: undefined, IsEditorMode: undefined },
  ...transportOptions()
})
dropIdentityClaim(client)

client.on('loggingIn', () => say('login sent'))
for (const name of ['join', 'play_status', 'resource_packs_info', 'start_game', 'spawn']) {
  client.on(name, () => say(name))
}
client.on('kick', packet => say(`disconnect ${packet.message}`))
client.on('error', error => say(`error ${error.message}`))
client.on('close', () => {
  say('close')
  setTimeout(() => process.exit(0), 200)
})
setTimeout(() => {
  say('timeout')
  process.exit(0)
}, 60000)
