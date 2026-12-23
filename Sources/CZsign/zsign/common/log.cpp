#include "log.h"

int ZLog::g_nLogLevel = ZLog::E_INFO;

void ZLog::_Print(const char* szLog, int nColor)
{
	if (g_nLogLevel <= E_NONE) {
		return;
	}

	const char* szColor = NULL;
	switch (nColor) {
		case 6:
			szColor = "\033[33m";
			break;
		case 12: 
			szColor = "\033[31m";
			break;
		default:
			break;
	}

	if (NULL != szColor) {
		write(STDOUT_FILENO, szColor, strlen(szColor));
	}
	write(STDOUT_FILENO, szLog, strlen(szLog));
	if (NULL != szColor) {
		write(STDOUT_FILENO, "\033[0m", 4);
	}
}

bool ZLog::Error(const char* szLog)
{
	_Print(szLog, 12);
	return false;
}

bool ZLog::ErrorV(const char* szFormat, ...)
{
	FORMAT_V(szFormat, szLog);
	_Print(szLog, 12);
	return false;
}

bool ZLog::Warn(const char* szLog)
{
	_Print(szLog, 6);
	return false;
}

bool ZLog::WarnV(const char* szFormat, ...)
{
	FORMAT_V(szFormat, szLog);
	_Print(szLog, 6);
	return false;
}

void ZLog::Print(const char* szLog)
{
	if (g_nLogLevel >= E_INFO) {
		_Print(szLog);
	}
}

void ZLog::PrintV(const char* szFormat, ...)
{
	if (g_nLogLevel >= E_INFO) {
		FORMAT_V(szFormat, szLog);
		_Print(szLog);
	}
}

void ZLog::DebugV(const char* szFormat, ...)
{
	if (g_nLogLevel >= E_DEBUG) {
		FORMAT_V(szFormat, szLog);
		_Print(szLog);
	}
}
