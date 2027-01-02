// What loads quietly once the first screen is there. It is one file, because that
// compresses better than several. The settings aren't in it: few open them, and signing in needs them alone, see pages.ts.
import './arrange'
import './aside'
import './clock'
import './motion'
import './pull'
import './texts'
import './tip'
import './views'
import css from './rest.css?inline'
export { ArchiveScreen } from './archive'
export { Boards, MeMenu, NewBoard } from './birdmenu'
export { CardDialog } from './card'
export { FilterLine, FilterMenu, Gets } from './filter'
export { ForYou } from './foryou'
export { Markdown } from './markdown'
export { BoardPanel, CardMenu, ListMenu } from './menus'
export { RecapList } from './recaplist'
export { Search } from './search'
export { snow } from './snow'
export { Share } from './share'
export { Shortcuts } from './shortcuts'
export { WhatsNew } from './whatsnew'

const styles = new CSSStyleSheet()
styles.replaceSync(css)
document.adoptedStyleSheets.push(styles)
