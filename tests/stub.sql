CREATE ROLE anon NOLOGIN; CREATE ROLE authenticated NOLOGIN; CREATE ROLE service_role NOLOGIN;
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
CREATE TABLE auth.users (id uuid PRIMARY KEY);
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES    TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon, authenticated, service_role;
CREATE TABLE public.profiles (id uuid PRIMARY KEY, role text);
INSERT INTO auth.users VALUES ('00000000-0000-0000-0000-0000000000aa'),('00000000-0000-0000-0000-0000000000bb'),('00000000-0000-0000-0000-0000000000cc');
INSERT INTO public.profiles VALUES ('00000000-0000-0000-0000-0000000000aa','admin'),('00000000-0000-0000-0000-0000000000bb','staff');
CREATE FUNCTION public.get_my_role() RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $$ SELECT role FROM public.profiles WHERE id = auth.uid(); $$;
CREATE FUNCTION public.is_admin() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public','pg_catalog'
AS $$ SELECT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND role = 'admin'); $$;
-- the household function exactly as exported from the project
CREATE FUNCTION public.fn_generate_household_id(full_address text) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $function$
DECLARE postal_code TEXT; block_num TEXT; unit_floor TEXT; unit_room TEXT; unit_combined TEXT; clean_address TEXT;
BEGIN
    clean_address := UPPER(TRIM(full_address));
    postal_code := substring(clean_address FROM 'SINGAPORE\s+(\d{6})');
    IF postal_code IS NULL THEN postal_code := substring(clean_address FROM '(\d{6})$'); END IF;
    block_num := substring(clean_address FROM '^([0-9]+[A-Z]?)');
    unit_floor := REGEXP_REPLACE(substring(clean_address FROM '(\d{1,2})\s*-\s*\d{2,4}'), '\s*-\s*\d{2,4}', '');
    unit_room  := REGEXP_REPLACE(substring(clean_address FROM '\d{1,2}\s*-\s*(\d{2,4})'), '\d{1,2}\s*-\s*', '');
    IF unit_floor IS NOT NULL AND unit_room IS NOT NULL THEN
        IF LENGTH(unit_floor) = 1 THEN unit_floor := '0' || unit_floor; END IF;
        unit_combined := unit_floor || '-' || unit_room;
    ELSE unit_combined := 'LANDED'; END IF;
    IF postal_code IS NULL OR block_num IS NULL THEN RETURN MD5(clean_address); END IF;
    RETURN postal_code || '_' || block_num || '_' || unit_combined;
END; $function$;
CREATE TABLE public.aac_member_details (
  registrationdocumentnumber text PRIMARY KEY, fullnamenative text NOT NULL, toaddressas text, dateofbirth date NOT NULL,
  gender varchar NOT NULL, phone varchar, resideswithinserviceboundarystr boolean NOT NULL, fulladdress text NOT NULL,
  currentmembershipstatus text, householdid text);
INSERT INTO public.aac_member_details (registrationdocumentnumber, fullnamenative, dateofbirth, gender, phone, resideswithinserviceboundarystr, fulladdress, currentmembershipstatus) VALUES
 ('S1111111A','JOINED MEMBER','1950-05-01','Male','(M) 91111111',true,'1, TEST ROAD, Singapore 111111','Joined'),
 ('S1212121Z','FORMER MEMBER','1949-01-01','Female','(H) 62222222',true,'2, OLD ROAD, Singapore 222222','Terminated'),
 ('S1313131Y','OUTSIDE MEMBER','1951-03-03','Male','(H) 69999999, (M) 98888888',false,'9, FAR ROAD, Singapore 999999','Joined'),
 ('S6666666F','CONFLICT MEMBER','1952-02-02','Female','92121212',true,'12, ANG MO KIO AVE 3, #05-123, Singapore 222222','Joined');
UPDATE public.aac_member_details SET householdid = public.fn_generate_household_id(fulladdress);
