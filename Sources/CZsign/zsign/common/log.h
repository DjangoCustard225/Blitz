#pragma once
#include "common.h"

class ZLog
{
public:
	enum eLogType
	{
		E_NONE = 0,
		E_ERROR = 1,
		E_WARN = 2,
		E_INFO = 3,
		E_DEBUG = 4
	};

public:
	static void Print(const char* szLog);
	static void PrintV(const char* szFormat, ...);
	static void DebugV(const char* szFormat, ...);
	static bool Warn(const char* szLog);
	static bool WarnV(const char* szFormat, ...);
	static bool Error(const char* szLog);
	static bool ErrorV(const char* szFormat, ...);
	static void SetLogLever(int nLogLevel) { g_nLogLevel = nLogLevel; }

private:
	static void _Print(const char* szLog, int nColor = 0);
	static int g_nLogLevel;
};
