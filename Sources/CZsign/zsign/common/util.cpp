#include "util.h"

uint32_t ZUtil::Swap(uint32_t value)
{
	value = ((value >> 8) & 0x00ff00ff) | ((value << 8) & 0xff00ff00);
	value = ((value >> 16) & 0x0000ffff) | ((value << 16) & 0xffff0000);
	return value;
}

uint64_t ZUtil::Swap(uint64_t value)
{
	value = (value & 0x00000000ffffffffULL) << 32 | (value & 0xffffffff00000000ULL) >> 32;
	value = (value & 0x0000ffff0000ffffULL) << 16 | (value & 0xffff0000ffff0000ULL) >> 16;
	value = (value & 0x00ff00ff00ff00ffULL) << 8 | (value & 0xff00ff00ff00ff00ULL) >> 8;
	return value;
}

uint32_t ZUtil::ByteAlign(uint32_t uValue, uint32_t uAlign)
{
	return (uValue + (uAlign - uValue % uAlign));
}

const char* ZUtil::StringFormatV(string& strFormat, const char* szFormatArgs, ...)
{
	FORMAT_V(szFormatArgs, szFormat);
	strFormat = szFormat;
	return strFormat.c_str();
}

string& ZUtil::StringReplace(string& context, const string& from, const string& to)
{
	size_t lookHere = 0;
	size_t foundHere;
	while ((foundHere = context.find(from, lookHere)) != string::npos) {
		context.replace(foundHere, from.size(), to);
		lookHere = foundHere + to.size();
	}
	return context;
}

const char* ZUtil::GetBaseName(const char* path)
{
	return ::basename((char*)path);
}

int ZUtil::builtin_clzll(uint64_t x)
{
	return x == 0 ? 64 : __builtin_clzll(x);
}
