import type { components, Member, Session as S } from './schema'

export type { ActorRef, Agent, ArchivedItem, Ask, Asking, Board, BoardSummary, BoardView, Card, CardView, Checklist, Comment, Event, HistoryEntry, Invite, Invited, Item, LatestCards, List, Me, Member, Older, PersonRef, SignInSettings, Somebody, Updates } from './schema'
export type Session = S
export type Role = Member['role']
type Schemas = components['schemas']
export type Attachment = Schemas extends { Attachment: infer A } ? A : { id: string; cardId: string; name: string; size: number; type: string; hasPreview: boolean; createdAt: string }
