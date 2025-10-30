# aPLib Internals

This document provides a high-level overview of the internal workings of the aPLib compression algorithm.

## Compression Flowchart

```
──────────────────────────────────────┼─────────────────────────────────────
                                      │
                                      ▼
       ┌──────────────────────────────────────────────────────┐
       │                INPUT STREAM (uncompressed)           │
       │------------------------------------------------------│
index→ │ c0  c1  c2  c3  c4  c5  c6  c7 ...                   │
       │ ↑                                                    │
       │ │                                                    │
       │ └── current position (EAX/ESI = index)               │
       └──────────────────────────────────────────────────────┘
                                      │
                                      │
                                      ▼
   ┌──────────────────────────────────────────────────────────┐
   │                   HASH SYSTEM (rolling)                  │
   │----------------------------------------------------------│
   │ for each byte position “p”:                              │
   │   key = (input[p] << 8) + input[p+1]                     │
   │   lookup[key] → last position with same 2 bytes          │
   │   hashtable[nexthashentry] = old lookup[key]             │
   │   lookup[key] = nexthashentry                            │
   │   nexthashentry++, hashptr++ (with wrap at 0x16800)      │
   └──────────────────────────────────────────────────────────┘
                                      │
                                      ▼
       ┌────────────────────────────────────────────────┐
       │                LOOKUP TABLE [256×256]          │
       │------------------------------------------------│
       │ Each entry → chain index (into hashtable)      │
       │ Example: lookup[‘A’][‘B’] = offset 0x5F20      │
       │ means hashtable[0x5F20] = older candidate idx  │
       └────────────────────────────────────────────────┘
                                      │
                                      ▼
┌──────────────────────────────────────────────────────────────┐
│                    HASH TABLE (0x16800 entries)              │
│--------------------------------------------------------------│
│ [0]     →  previous occurrence offset                        │
│ [1]     →  next in chain                                     │
│  ...                                                         │
│ [0x167FF] → oldest before wrap                               │
│--------------------------------------------------------------│
│ Circular buffer:  when nexthashentry - hash_base > 0x16800,  │
│   advance hash_base (drop oldest)                            │
└──────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
                 ┌──────────────────────────────────┐
                 │      Candidate Chain Traversal   │
                 │──────────────────────────────────│
                 │ edi = lookup[key]                │
                 │ repeat up to 2048 iterations:    │
                 │   candidate = org_input_1 + edi  │
                 │   if (candidate < index):        │
                 │       compare bytes forward      │
                 │       count match length         │
                 │       update best if longer      │
                 │   edi = hashtable[edi]           │
                 │   handle wrap at 0x16800         │
                 └──────────────────────────────────┘
                                      │
                                      ▼
┌──────────────────────────────────────────────────────────────┐
│           RESULT: Best Candidate (written to struct)         │
│--------------------------------------------------------------│
│ [esp+04] = Candidate → { cdd_len, cdd_dist } updated         │
│ cdd_len  = longest match length                              │
│ cdd_dist = index - best_candidate_position                   │
│--------------------------------------------------------------│
│ RETURN → compressor uses this pair for LZ encoding           │
└──────────────────────────────────────────────────────────────┘
```
