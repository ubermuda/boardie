import type { ActorRef, components, Member, Session as S } from './schema'

export type { ActorRef, Agent, AlikeCards, ArchivedItem, Ask, Asking, Assigned, AssignedCard, Board, BoardSummary, BoardView, Card, CardView, Checklist, Comment, Confirming, Event, Found, FoundCard, HistoryEntry, Invite, Invited, Item, LabelInUse, LatestCards, Leaving, Link, List, Me, Member, Older, PersonRef, Release, SignInSettings, Somebody, Updates, View } from './schema'
export type Session = S
export type Role = Member['role']
/** Who is busy on a card right now. Without `on` they stopped. */
export interface Sign { cardId: string; who: ActorRef; on?: 'thinking' | 'comment' | 'description' | 'card'; ended?: boolean }
type Schemas = components['schemas']
export type Attachment = Schemas extends { Attachment: infer A } ? A : { id: string; cardId: string; name: string; size: number; type: string; hasPreview: boolean; createdAt: string }
