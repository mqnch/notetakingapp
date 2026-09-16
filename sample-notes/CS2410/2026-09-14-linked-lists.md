# Linked Lists

## Overview

A **linked list** stores elements in nodes, each pointing to the next.

## Complexity

| Operation | Time |
|-----------|------|
| insert at head | O(1) |
| search | O(n) |
| delete | O(n) |

## Example (C)

```c
typedef struct Node {
    int value;
    struct Node *next;
} Node;

Node *insert_head(Node *head, int value) {
    Node *n = malloc(sizeof(Node));
    n->value = value;
    n->next = head;
    return n;
}
```

## Notes

- Prefer arrays when random access matters
- Linked lists shine for frequent head inserts
