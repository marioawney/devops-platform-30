import { randomUUID } from 'node:crypto';

const MAX_TITLE_LENGTH = 200;
const STATUSES = new Set(['open', 'done']);

export class ValidationError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ValidationError';
  }
}

// In-memory store for day 1. It is swapped for Postgres on a later day, which
// is why every route already goes through this class instead of touching data
// directly.
export class TaskStore {
  #tasks = new Map();

  list() {
    return [...this.#tasks.values()];
  }

  get(id) {
    return this.#tasks.get(id) ?? null;
  }

  create(input) {
    if (typeof input?.title !== 'string' || input.title.trim() === '') {
      throw new ValidationError('title is required');
    }
    const title = input.title.trim();
    if (title.length > MAX_TITLE_LENGTH) {
      throw new ValidationError(`title must be ${MAX_TITLE_LENGTH} characters or fewer`);
    }
    const status = input.status ?? 'open';
    if (!STATUSES.has(status)) {
      throw new ValidationError(`status must be one of: ${[...STATUSES].join(', ')}`);
    }
    const task = {
      id: randomUUID(),
      title,
      status,
      createdAt: new Date().toISOString(),
    };
    this.#tasks.set(task.id, task);
    return task;
  }
}
