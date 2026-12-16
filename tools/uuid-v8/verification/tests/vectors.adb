-- SPDX-License-Identifier: MPL-2.0
with Ada.Text_IO; use Ada.Text_IO;
with UUID_Bytes; use UUID_Bytes;

procedure Vectors is
   use type Byte;
   Hex : constant String := "0123456789abcdef";

   procedure Domain_Case (Data : Byte_Array) is
   begin
      Put_Line (if Valid_Domain (Data) then "1" else "0");
   end Domain_Case;

   Value : UUID;
begin
   Domain_Case ((1 .. 0 => 0));
   for B in Byte range 0 .. 127 loop
      Domain_Case ((0 => B));
      Domain_Case ((65, B, 90));
   end loop;
   Domain_Case ((16#C3#, 16#A9#));
   Domain_Case ((16#F0#, 16#9F#, 16#98#, 16#80#));

   for Seed in Byte loop
      for I in Value'Range loop
         Value (I) := Seed + Byte (I);
      end loop;
      Value (6) := 16#70# or (Seed and 16#0F#);
      Set_Version_8 (Value);
      for B of Value loop
         Put (Hex (1 + Integer (B / 16)));
         Put (Hex (1 + Integer (B mod 16)));
      end loop;
      New_Line;
   end loop;
end Vectors;
