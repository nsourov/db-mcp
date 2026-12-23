#pragma once

typedef void (*dbmcp_event_cb)(const char *event);

char *dbmcp_start(const char *data_dir, dbmcp_event_cb callback);
char *dbmcp_call(const char *method, const char *args_json);
void dbmcp_free(char *s);
