// The icons an agent can have. The names are those of access.Icons on the server.
// Each is a file of its own, so only the ones on screen are downloaded.
import claude from '@lobehub/icons-static-svg/icons/claude-color.svg?url'
import codex from '@lobehub/icons-static-svg/icons/codex.svg?url'
import cursor from '@lobehub/icons-static-svg/icons/cursor.svg?url'
import opencode from './logos/opencode.svg?url'
import gemini from '@lobehub/icons-static-svg/icons/gemini-color.svg?url'
import copilot from '@lobehub/icons-static-svg/icons/githubcopilot.svg?url'
import pi from '@lobehub/icons-static-svg/icons/pi.svg?url'
import robot from 'lucide-static/icons/bot.svg?url'
import bug from 'lucide-static/icons/bug.svg?url'
import clock from 'lucide-static/icons/clock.svg?url'
import code from 'lucide-static/icons/code.svg?url'
import database from 'lucide-static/icons/database.svg?url'
import home from 'lucide-static/icons/house.svg?url'
import mail from 'lucide-static/icons/mail.svg?url'
import rocket from 'lucide-static/icons/rocket.svg?url'
import server from 'lucide-static/icons/server.svg?url'
import sparkles from 'lucide-static/icons/sparkles.svg?url'
import terminal from 'lucide-static/icons/terminal.svg?url'
import wrench from 'lucide-static/icons/wrench.svg?url'

/** Logos stay as their company draws them: in their own colors, or in black or white. */
export const logos: Partial<Record<string, { name: string; file: string; colors?: true }>> = {
  claude: { name: 'Claude', file: claude, colors: true },
  codex: { name: 'Codex', file: codex },
  gemini: { name: 'Gemini', file: gemini, colors: true },
  copilot: { name: 'GitHub Copilot', file: copilot },
  opencode: { name: 'OpenCode', file: opencode },
  cursor: { name: 'Cursor', file: cursor },
  pi: { name: 'Pi', file: pi },
}

export const pictures: Partial<Record<string, { name: string; file: string }>> = {
  robot: { name: 'Robot', file: robot }, terminal: { name: 'Terminal', file: terminal }, code: { name: 'Code', file: code }, clock: { name: 'Clock', file: clock },
  server: { name: 'Server', file: server }, database: { name: 'Database', file: database }, home: { name: 'Home', file: home }, mail: { name: 'Mail', file: mail },
  wrench: { name: 'Wrench', file: wrench }, bug: { name: 'Bug', file: bug }, rocket: { name: 'Rocket', file: rocket }, sparkles: { name: 'Sparkles', file: sparkles },
}
