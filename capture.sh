#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}" "${CAPTURE_DIR:?Set CAPTURE_DIR for screenshots}"
run_timed() { /usr/bin/time -p "$@"; }
run_timed mkdir -p "$CAPTURE_DIR"
run_timed node --input-type=module <<'CAPTURE'
import { createRequire } from 'node:module'
import { readFileSync, mkdirSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
const url = process.env.CAPTURE_URL
const output = resolve(process.env.CAPTURE_DIR)
if (!url || !output) throw new Error('CAPTURE_URL and CAPTURE_DIR are required.')
let parsed
try { parsed = new URL(url) } catch { throw new Error('CAPTURE_URL must be an absolute URL.') }
mkdirSync(output, { recursive: true })
const runtime = join(process.env.HOME, '.local/share/omgithub-playwright')
const require = createRequire(join(runtime, 'package.json'))
const { chromium } = require('playwright')
const config = JSON.parse(readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'))
if (process.platform === 'linux') process.env.DISPLAY ||= ':' + readFileSync(join(runtime, 'display'), 'utf8').trim()
const logTime = (label, start) => console.log(`${label}: ${(performance.now() - start).toFixed(0)}ms`)
let browser
let exitCode = 0
try {
  let stamp = performance.now()
  try { browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 }) }
  catch (error) { error.exitCode = 75; throw error }
  logTime('Browser launch', stamp)
  for (const [name, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
    stamp = performance.now()
    let page
    try { page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 }) }
    catch (error) { error.exitCode = 75; throw error }
    page.setDefaultTimeout(30000)
    const defects = []
    page.on('pageerror', error => defects.push(`JavaScript error: ${error.message}`))
    page.on('response', response => {
      if (new URL(response.url()).origin === parsed.origin && response.status() >= 400) {
        if (response.status() >= 500) defects.push(`temporary HTTP ${response.status()} for ${response.url()}`)
        else defects.push(`HTTP ${response.status()} for ${response.url()}`)
      }
    })
    let response
    try { response = await page.goto(url, { waitUntil: 'load', timeout: 45000 }) }
    catch (error) { error.exitCode = 75; throw error }
    if (!response || response.status() >= 500 || response.status() === 408 || response.status() === 429) {
      const error = new Error(`Preview navigation temporarily failed${response ? ` (HTTP ${response.status()})` : ''}`)
      error.exitCode = 75
      throw error
    }
    if (!response.ok()) throw new Error(`Preview returned HTTP ${response.status()}.`)
    try {
      await page.locator('#game').waitFor({ state: 'visible', timeout: 15000 })
      await page.waitForFunction(() => document.fonts.status === 'loaded', { timeout: 10000 })
      const rendered = await page.evaluate(() => {
        const canvas = document.querySelector('#game')
        if (!canvas || canvas.width < 100 || canvas.height < 100) return false
        const context = canvas.getContext('2d')
        const data = context.getImageData(0, 0, canvas.width, canvas.height).data
        let variation = 0
        for (let i = 0; i < data.length; i += Math.max(4, Math.floor(data.length / 3000 / 4) * 4)) {
          if (data[i] !== data[0] || data[i + 1] !== data[1] || data[i + 2] !== data[2]) variation++
          if (variation > 20) break
        }
        return variation > 20 && document.title.includes('APEX RUN')
      })
      if (!rendered) throw new Error('The racing canvas did not render visible game content.')
      const start = page.locator('#start')
      if (await start.isVisible()) await start.click()
      await page.waitForTimeout(1200)
      if (defects.length) {
        const transient = defects.some(item => item.startsWith('temporary HTTP'))
        const error = new Error(defects.join('\n'))
        if (transient) error.exitCode = 75
        throw error
      }
      await page.screenshot({ path: join(output, `final-${name}.png`), timeout: 30000 })
      console.log(`Captured ${name}: ${width}x${height} → ${join(output, `final-${name}.png`)}`)
    } catch (error) {
      if (error.name === 'TimeoutError' || !browser.isConnected()) error.exitCode = 75
      throw error
    } finally { await page.close().catch(() => {}) }
    logTime(`Rendered and captured ${name}`, stamp)
  }
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  if (browser) {
    const stamp = performance.now()
    try { await browser.close() } catch (error) { console.error(error); exitCode ||= 75 }
    logTime('Browser close', stamp)
  }
}
process.exitCode = exitCode
CAPTURE
