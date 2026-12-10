-- SPDX-License-Identifier: MPL-2.0
with Interfaces;

package UUID_Bytes with SPARK_Mode, Pure is
   subtype Byte is Interfaces.Unsigned_8;
   use type Byte;
   type Byte_Array is array (Natural range <>) of Byte;
   subtype UUID is Byte_Array (0 .. 15);

   function Valid_Domain (Domain : Byte_Array) return Boolean
     with Global => null,
          Post => Valid_Domain'Result =
            (Domain'Length > 0 and then
             (for all B of Domain => B in 16#21# .. 16#7E# and B /= 16#3A#));

   procedure Set_Version_8 (Value : in out UUID)
     with Global => null,
          Post => Value (6) / 16 = 8
            and Value (6) mod 16 = Value'Old (6) mod 16
            and (for all I in Value'Range =>
                   (if I /= 6 then Value (I) = Value'Old (I)));
end UUID_Bytes;
