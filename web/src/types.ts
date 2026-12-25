import type { components, Session as S } from './schema'

export type { ActorRef, Agent, ArchivedItem, Asking, Board, BoardSummary, BoardView, Card, CardView, Checklist, Comment, Event, HistoryEntry, Item, List, SignInSettings, Updates } from './schema'
export type Session = S
type Schemas = components['schemas']
export type Attachment = Schemas extends { Attachment: infer A } ? A : { id: string; cardId: string; name: string; size: number; type: string; hasPreview: boolean; createdAt: string }
