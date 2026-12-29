#pragma once
#include "presentation.h"

namespace mochi {
struct Skin {
    bool dark{}, contrast{};
    COLORREF bg{},footer{},ink{},sub{},hover{},edge{},highlight{};
    void read();
    COLORREF color(Status s, bool text) const;
};
void fill(HDC dc, RECT rect, COLORREF color);
Icon trayIcon(Status status, int pixels);
enum class Part { Heading, Settings, Entry, Windows, Quit, Back, Empty, Prev, Next };
struct Art {
    int dpi=96;
    bool zh=true;
    Skin skin;
    int px(int value) const { return MulDiv(value,dpi,96); }
    void paint(HDC dc,RECT area,Part part,bool hot,bool focus,
               const std::wstring& caption, const Row* row=nullptr, int number=0,
               const std::wstring& extra=L"") const;
};
}
