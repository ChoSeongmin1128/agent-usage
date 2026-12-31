#ifndef AGENTUSAGE_CORE_H
#define AGENTUSAGE_CORE_H

#include <stddef.h>

// 앱이 맡는 일. 여러 스레드에서 한꺼번에 불릴 수 있고, call이 준 글자는 release로 돌려준다.
typedef struct {
    void * _Nullable context;
    char * _Nullable (* _Nonnull call)(void * _Nullable context, const char * _Nonnull request);
    void (* _Nonnull release)(void * _Nullable context, char * _Nullable text);
} AgentUsageHost;

// 글을 쓸 언어("ko"나 "en"). 다른 함수를 부르기 전에 한 번 부른다.
void agentusage_choose_language(const char * _Nonnull language);

// 인자는 모두 JSON 글자다. 답은 agentusage_release로 돌려준다.
char * _Nullable agentusage_call(const char * _Nonnull directory, AgentUsageHost host, const char * _Nonnull call);

// 파일도 서버도 쓰지 않는 계산. 화면 스레드에서 바로 불러도 된다.
char * _Nullable agentusage_compute(const char * _Nonnull question);

int agentusage_command(const char * _Nonnull directory, const char * _Nonnull version, AgentUsageHost host,
                       const char * _Nonnull arguments);

void agentusage_release(char * _Nullable text);

#endif
