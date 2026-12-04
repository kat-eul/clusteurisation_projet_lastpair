// Mesure les erreurs vues par les clients pendant une mise en production (S4 : « sans requête en erreur »).
// Une sonde envoie des requêtes en continu à la boutique, à travers le reverse proxy, jusqu'à ce qu'on
// l'arrête, puis affiche le nombre de requêtes en erreur.
//
// Utilisation : lancer la sonde, déclencher le déploiement (fusion dans main -> CI), attendre que la
// nouvelle version apparaisse, puis appuyer sur Entrée (ou Ctrl+C) pour obtenir le bilan.
//   node scripts/update-check.mjs
//
// Erreur = pas de réponse (réseau, délai dépassé) ou statut HTTP différent de 200.
// Variables : HOST (défaut app.localhost), TARGET (adresse du proxy, défaut PROXY_URL sur le runner du lab,
//   sinon http://127.0.0.1:<LAB_HTTP_PORT|80>), CONCURRENCY (requêtes simultanées, défaut 5),
//   INTERVAL_MS (pause entre deux requêtes d'un même client, défaut 0 : au plus vite),
//   TIMEOUT_MS (défaut 5000), DURATION (arrêt auto en secondes),
//   REPORT_MD (fichier auquel ajouter le bilan en Markdown ; en CI : $GITHUB_STEP_SUMMARY, affiché sur la page du run).
// En CI, la sonde tourne en arrière-plan et s'arrête sur SIGTERM (kill).
// Code de sortie : 1 s'il y a eu au moins une erreur, 0 sinon.
import http from 'node:http'
import { appendFileSync } from 'node:fs'

const target = new URL(process.env.TARGET ?? process.env.PROXY_URL ?? `http://127.0.0.1:${process.env.LAB_HTTP_PORT ?? 80}`)
const host = process.env.HOST ?? 'app.localhost'
const concurrency = Number(process.env.CONCURRENCY ?? 5)
const timeout = Number(process.env.TIMEOUT_MS ?? 5000)
const duration = Number(process.env.DURATION ?? 0)
const interval = Number(process.env.INTERVAL_MS ?? 0)
// Le front (nginx), l'API seule, et l'API avec la base : chaque couche de la mise à jour est observée.
const paths = ['/', '/api/version', '/api/drops']

const agent = new http.Agent({ keepAlive: true, maxSockets: concurrency })
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
const started = Date.now()
const at = () => ((Date.now() - started) / 1000).toFixed(1)
const clock = () => new Date().toLocaleTimeString('fr-FR')

// Une requête GET vers le proxy avec le nom d'hôte de l'environnement (le proxy route selon Host).
// Pas de fetch : il ignore l'en-tête Host.
function get(path) {
  return new Promise((resolve) => {
    const req = http.get({ host: target.hostname, port: target.port || 80, path, agent, headers: { host }, timeout }, (res) => {
      let body = ''
      res.setEncoding('utf8')
      res.on('data', (chunk) => { body += chunk })
      res.on('end', () => resolve({ status: res.statusCode, body }))
      res.on('error', (err) => resolve({ error: err.code ?? err.message }))
    })
    req.on('timeout', () => req.destroy(new Error('TIMEOUT')))
    req.on('error', (err) => resolve({ error: err.code ?? err.message }))
  })
}

const stats = { total: 0, errors: 0, byKind: {}, firstError: null, lastError: null, versions: [] }
let running = true

async function probe(worker) {
  for (let i = worker; running; i++) {
    if (interval) await sleep(interval)
    const path = paths[i % paths.length]
    const res = await get(path)
    stats.total++
    if (res.status === 200) {
      if (path === '/api/version') {
        let version = null
        try { version = JSON.parse(res.body).version } catch {}
        if (version && version !== stats.versions.at(-1)?.version) {
          stats.versions.push({ version, at: clock() })
          console.log(`[${clock()}] version servie : ${version}`)
        }
      }
      continue
    }
    const kind = `${path} -> ${res.error ?? `HTTP ${res.status}`}`
    stats.errors++
    stats.byKind[kind] = (stats.byKind[kind] ?? 0) + 1
    stats.firstError ??= clock()
    stats.lastError = clock()
    if (stats.byKind[kind] === 1) console.log(`[${clock()}] ERREUR ${kind}`)
    await sleep(100)   // pas de rafale de requêtes quand le proxy est injoignable
  }
}

console.log(`Sonde : http://${host} via ${target.origin}, ${concurrency} requêtes simultanées sur ${paths.join(', ')}`)
console.log(`Lancez le déploiement, puis appuyez sur Entrée (ou Ctrl+C) pour arrêter et afficher le bilan.${duration ? ` Arrêt automatique dans ${duration} s.` : ''}\n`)
const workers = Array.from({ length: concurrency }, (_, w) => probe(w))
const progress = setInterval(() => console.log(`[${clock()}] ${stats.total} requêtes, ${stats.errors} en erreur`), 15000)

// Arrêt : Entrée (fiable dans Git Bash, où Ctrl+C peut tuer Node sans lui laisser afficher le bilan),
// Ctrl+C, ou DURATION écoulée.
await new Promise((resolve) => {
  process.stdin.once('data', resolve)
  process.once('SIGINT', resolve)
  process.once('SIGTERM', resolve)
  if (duration) setTimeout(resolve, duration * 1000)
})
running = false
process.stdin.pause()
clearInterval(progress)
await Promise.all(workers)
agent.destroy()

const seconds = at()
console.log('\n========== Bilan ==========')
console.log(`Durée de mesure  : ${seconds} s`)
console.log(`Requêtes         : ${stats.total} (${(stats.total / seconds).toFixed(0)}/s)`)
console.log(`Versions servies : ${stats.versions.map((v) => `${v.version} (dès ${v.at})`).join(' -> ') || 'aucune réponse de /api/version'}`)
if (stats.versions.length < 2) console.log('                   (pas de changement de version observé : le déploiement a-t-il eu lieu ?)')
if (stats.errors) {
  console.log(`Erreurs entre    : ${stats.firstError} et ${stats.lastError}`)
  for (const [kind, n] of Object.entries(stats.byKind).sort((a, b) => b[1] - a[1])) console.log(`  ${String(n).padStart(6)}  ${kind}`)
}
console.log(`ERREURS : ${stats.errors}`)

// Bilan Markdown (résumé du run GitHub Actions).
if (process.env.REPORT_MD) {
  const versions = stats.versions.map((v) => `\`${v.version}\` (dès ${v.at})`).join(' → ') || 'aucune réponse de `/api/version`'
  const md = [
    `## ${stats.errors ? '❌' : '✅'} Mise en production : ${stats.errors} requête(s) en erreur`,
    '',
    `Sonde continue sur \`http://${host}\` (${paths.map((p) => `\`${p}\``).join(', ')}, ${concurrency} requêtes simultanées), du début à la fin du déploiement.`,
    '',
    '| Mesure | Valeur |',
    '|---|---|',
    `| Durée de mesure | ${seconds} s |`,
    `| Requêtes | ${stats.total} (${(stats.total / seconds).toFixed(0)}/s) |`,
    `| Versions servies | ${versions}${stats.versions.length < 2 ? ' — pas de changement de version observé' : ''} |`,
    `| **Erreurs** | **${stats.errors}**${stats.errors ? ` (entre ${stats.firstError} et ${stats.lastError})` : ''} |`,
    '',
  ]
  if (stats.errors) {
    md.push('| Requête | Erreurs |', '|---|---|')
    for (const [kind, n] of Object.entries(stats.byKind).sort((a, b) => b[1] - a[1])) md.push(`| \`${kind}\` | ${n} |`)
    md.push('')
  }
  appendFileSync(process.env.REPORT_MD, md.join('\n') + '\n')
}
process.exit(stats.errors > 0 ? 1 : 0)
