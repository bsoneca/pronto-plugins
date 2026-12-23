-- A seat is taken once: the unique index makes a second claim wait for the first to commit.
CREATE TABLE seat (n int PRIMARY KEY, who text NOT NULL);
