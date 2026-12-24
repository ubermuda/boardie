// What moves behind setup and sign-in: lists that slide by at an angle. It is only
// there to look at.
import { Check, Clip, Speech, Text } from './ui'

// name, color, then cards: title, and "t" for a description, "c2/4", "s3" or
// "f1" for the counts.
type Sample = [string, string, ...[string, string?][]]
const samples: Sample[][] = [
  [['To do', 'sky', ['Book the train to Lisbon', 't c1/3'], ['Call the plumber'], ['Compare paint colors', 'f3']], ['Ideas', 'lilac', ['Build a bench for the balcony', 't s2'], ['Learn to make ramen']], ['This week', 'amber', ['Water the plants'], ['Return the library books', 's1'], ['Fix the kitchen drawer', 'c2/4']]],
  [['Doing', 'amber', ['Write the wedding speech', 't s4'], ['Sort the photos from summer', 'c12/40 f2']], ['Done', 'lime', ['Renew the passport', 'c3/3'], ['Clean the bike'], ['Send the invoices', 'f2']], ['Next', 'sky', ['Plan the garden', 't c0/5'], ['Try the new bakery']]],
  [['Launch', 'rose', ['Choose a name', 's6'], ['Draw the logo', 't f4'], ['Find five beta testers', 'c2/5']], ['Reading', 'lilac', ['The Left Hand of Darkness', 's1'], ['A cookbook for two']], ['To do', 'sky', ['Buy a birthday present', 'c1/2'], ['Change the tires'], ['Book the dentist']]],
  [['Next', 'lime', ['Pack for the trip', 't c4/9'], ['Water filter'], ['Print the tickets', 'f2']], ['Waiting', 'amber', ['Quote for the roof', 's2 f1'], ['Answer from the school']], ['Done', 'lime', ['Paint the hallway', 'c6/6'], ['Sell the old sofa', 's3'], ['Oil the door']]],
  [['Ideas', 'sky', ['A weekend by the sea', 't'], ['Grow tomatoes', 'c0/3'], ['Record a song']], ['Doing', 'rose', ['Learn the guitar solo', 's1'], ['Repair the lamp', 't f1']], ['This week', 'lilac', ['Cook for eight', 'c3/7'], ['Write to Grandma'], ['Update the budget', 'f1']]],
]
const icons = { t: Text, c: Check, s: Speech, f: Clip }

// Enough columns for a wide window. The second time around they start elsewhere.
const columns = [...samples, ...samples.map(([first, ...rest]) => [...rest, first!])]

export const Drift = () => (
  <div class="drift" aria-hidden="true">
    <div>{columns.map((lists, i) => (
      // The same three times: moving by one of them ends where it began.
      <div key={i}>{[0, 1, 2].map((n) => lists.map(([name, color, ...cards]) => (
        <div class="list" data-lc={color} key={n + name}>
          <span class="name">{name}</span>
          {cards.map(([title, meta]) => <div class="card" key={title}><span class="title">{title}</span>
            {meta && <span class="meta">{meta.split(' ').map((m) => { const Icon = icons[m[0] as keyof typeof icons]; return <span key={m}><Icon />{m.slice(1)}</span> })}</span>}</div>)}
        </div>
      )))}</div>
    ))}</div>
  </div>
)
