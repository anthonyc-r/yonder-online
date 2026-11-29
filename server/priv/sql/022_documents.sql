CREATE TABLE yonder_document_pages (
    world_id uuid NOT NULL REFERENCES yonder_worlds(id),
    page_id bigint NOT NULL,
    revision bigint NOT NULL,
    payload bytea NOT NULL CHECK(octet_length(payload) <= 65536),
    PRIMARY KEY(world_id,page_id)
);
CREATE TABLE yonder_document_members (
    world_id uuid NOT NULL,
    document_id bigint NOT NULL,
    page_number integer NOT NULL CHECK(page_number BETWEEN 1 AND 100),
    page_id bigint NOT NULL,
    PRIMARY KEY(world_id,document_id,page_number),
    FOREIGN KEY(world_id,page_id) REFERENCES yonder_document_pages(world_id,page_id)
);
CREATE TABLE yonder_rule_epochs (rule text PRIMARY KEY, activated_ms bigint NOT NULL);
INSERT INTO yonder_rule_epochs VALUES ('quality_decay', floor(extract(epoch FROM clock_timestamp())*1000)::bigint);
CREATE TABLE yonder_print_source (
    world_id uuid NOT NULL,
    press_id bigint NOT NULL,
    page_number integer NOT NULL CHECK(page_number BETWEEN 1 AND 100),
    payload bytea NOT NULL CHECK(octet_length(payload) <= 65536),
    PRIMARY KEY(world_id,press_id,page_number)
);
